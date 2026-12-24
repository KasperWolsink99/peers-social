"""Transport protocol tests; require neither Xcode nor app instances."""
from contextlib import ExitStack
import base64
import json
import socket
import struct

import pytest

from support.relay import PeerRelay


class WirePeer:
    def __init__(self, relay, endpoint, *, token=None):
        self.socket = socket.create_connection(("127.0.0.1", relay.port), timeout=3)
        self.socket.settimeout(3)
        self.send(type="register", version=1, endpoint=endpoint,
                  context=base64.b64encode(endpoint.encode()).decode(),
                  token=relay.token if token is None else token)

    def close(self):
        self.socket.close()

    def send(self, **frame):
        data = json.dumps(frame).encode()
        # Deliberately split framing and body across writes.
        self.socket.sendall(struct.pack("!I", len(data))[:2])
        self.socket.sendall(struct.pack("!I", len(data))[2:] + data)

    def _exact(self, count):
        result = b""
        while len(result) < count:
            chunk = self.socket.recv(count - len(result))
            assert chunk, "Relay closed unexpectedly"
            result += chunk
        return result

    def receive(self, kind):
        size, = struct.unpack("!I", self._exact(4))
        frame = json.loads(self._exact(size))
        assert frame["type"] == kind, frame
        return frame


@pytest.fixture
def wire_peers():
    with ExitStack() as stack:
        relay = stack.enter_context(PeerRelay())
        alice = WirePeer(relay, "alice")
        stack.callback(alice.close)
        bob = WirePeer(relay, "bob")
        stack.callback(bob.close)
        alice.receive("registered")
        bob.receive("registered")
        yield relay, alice, bob


def discover(relay, alice, bob):
    relay.set_nearby("alice", "bob")
    assert alice.receive("found")["context"] == base64.b64encode(b"bob").decode()
    assert bob.receive("found")["endpoint"] == "alice"


def request(alice, bob):
    alice.send(type="request", endpoint="bob", id="request", context="AAE=")
    assert "message" not in alice.receive("ack")
    link = alice.receive("connecting")["link"]
    incoming = bob.receive("incoming")
    assert incoming["context"] == "AAE="
    assert incoming["link"] == link
    return link


def connect(alice, bob):
    link = request(alice, bob)
    bob.send(type="accept", endpoint="alice", link=link, accepted=True)
    alice.receive("verify")
    bob.receive("verify")
    alice.send(type="verify", endpoint="bob", link=link, accepted=True)
    # Even after one verification, payloads must not be forwarded.
    alice.send(type="payload", endpoint="bob", link=link, id="early", data="AA==")
    assert alice.receive("ack")["message"] == "Peer is not connected"
    bob.send(type="verify", endpoint="alice", link=link, accepted=True)
    alice.receive("connected")
    bob.receive("connected")
    return link


def test_requires_proximity_and_bilateral_verification(wire_peers):
    relay, alice, bob = wire_peers
    alice.send(type="request", endpoint="bob", id="absent", context="AA==")
    assert alice.receive("ack")["message"] == "Peer is not discoverable"
    discover(relay, alice, bob)
    link = connect(alice, bob)
    for sender, receiver, endpoint in ((alice, bob, "bob"), (bob, alice, "alice")):
        for index in range(3):
            payload = base64.b64encode(bytes(range(256)) * (index + 1)).decode()
            sender.send(type="payload", endpoint=endpoint, link=link, id=str(index), data=payload)
            assert sender.receive("ack") == {"type": "ack", "id": str(index)}
            assert receiver.receive("payload")["data"] == payload


def test_departure_disconnects_and_old_approval_cannot_connect(wire_peers):
    relay, alice, bob = wire_peers
    discover(relay, alice, bob)
    old = request(alice, bob)
    relay.set_nearby("alice", "bob", False)
    for peer in (alice, bob):
        peer.receive("lost")
        assert peer.receive("disconnected")["link"] == old
    discover(relay, alice, bob)
    bob.send(type="accept", endpoint="alice", link=old, accepted=True)
    connect(alice, bob)


def test_verification_rejection_reaches_both_peers(wire_peers):
    relay, alice, bob = wire_peers
    discover(relay, alice, bob)
    link = request(alice, bob)
    bob.send(type="accept", endpoint="alice", link=link, accepted=True)
    alice.receive("verify")
    bob.receive("verify")
    alice.send(type="verify", endpoint="bob", link=link, accepted=False)
    assert alice.receive("rejected")["link"] == link
    assert bob.receive("rejected")["link"] == link
    # Rejected connections do not poison a subsequent attempt.
    connect(alice, bob)


def test_peer_socket_close_emits_loss_and_disconnect(wire_peers):
    relay, alice, bob = wire_peers
    discover(relay, alice, bob)
    link = connect(alice, bob)
    bob.close()
    assert alice.receive("lost")["endpoint"] == "bob"
    assert alice.receive("disconnected")["link"] == link


def test_invalid_token_cannot_join_relay():
    with PeerRelay() as relay:
        peer = WirePeer(relay, "intruder", token="wrong")
        try:
            peer.receive("error")
            assert relay.registered() == set()
        finally:
            peer.close()


def test_held_payloads_resume_in_order(wire_peers):
    relay, alice, bob = wire_peers
    discover(relay, alice, bob)
    link = connect(alice, bob)
    relay.hold_payloads("alice", "bob")
    payloads = [base64.b64encode(bytes([index])).decode() for index in range(3)]
    for index, payload in enumerate(payloads):
        alice.send(type="payload", endpoint="bob", link=link, id=str(index), data=payload)
        alice.receive("ack")
    bob.socket.settimeout(0.2)
    with pytest.raises(socket.timeout):
        bob.socket.recv(1)
    bob.socket.settimeout(3)
    relay.hold_payloads("alice", "bob", False)
    assert [bob.receive("payload")["data"] for _ in payloads] == payloads


def test_disconnect_discards_held_payloads(wire_peers):
    relay, alice, bob = wire_peers
    discover(relay, alice, bob)
    link = connect(alice, bob)
    relay.hold_payloads("alice", "bob")
    alice.send(type="payload", endpoint="bob", link=link, id="held", data="AA==")
    alice.receive("ack")
    relay.set_nearby("alice", "bob", False)
    for peer in (alice, bob):
        peer.receive("lost")
        peer.receive("disconnected")
    discover(relay, alice, bob)
    link = connect(alice, bob)
    relay.hold_payloads("alice", "bob", False)
    alice.send(type="payload", endpoint="bob", link=link, id="fresh", data="AQ==")
    alice.receive("ack")
    assert bob.receive("payload")["data"] == "AQ=="


def test_relay_stops_with_registered_client_still_connected():
    with ExitStack() as stack:
        with PeerRelay() as relay:
            peer = WirePeer(relay, "alice")
            stack.callback(peer.close)
            peer.receive("registered")
        assert not relay._thread.is_alive()
        assert peer.socket.recv(1) == b""
