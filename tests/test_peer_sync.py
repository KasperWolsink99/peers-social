"""Shared application scenarios: platform lifecycle lives entirely in peer_apps."""
import base64

from support.client import wait_until


def prepare(peer_apps):
    alice, bob, relay = peer_apps
    alice.create_profile(username="alice", name="Alice")
    bob.create_profile(username="bob", name="Bob")
    wait_until(relay.registered, lambda endpoints: endpoints == {"alice", "bob"})
    assert alice.peers()["peers"] == []
    assert bob.peers()["peers"] == []
    return alice, bob, relay


def discover(alice, bob, relay):
    relay.set_nearby("alice", "bob")
    wait_until(alice.peers, lambda state: any(p["endpointId"] == "bob" for p in state["peers"]))
    wait_until(bob.peers, lambda state: any(p["endpointId"] == "alice" for p in state["peers"]))


def connect(alice, bob):
    alice.connect("bob")
    wait_until(bob.peers, lambda state: state.get("incomingRequest", {}).get("endpointId") == "alice")
    bob.respond("alice", True)
    wait_synced(alice)
    wait_synced(bob)


def wait_synced(app):
    return wait_until(app.peers, lambda state: bool(state["peers"]) and all(
        p["status"] == "connected" and p.get("lastSyncAt") is not None for p in state["peers"]
    ))


def wait_post(app, post, image):
    feed = wait_until(app.get_feed, lambda posts: any(p["id"] == post["id"] for p in posts))
    received = next(p for p in feed if p["id"] == post["id"])
    assert received["posterId"] == post["posterId"]
    assert received["description"] == post["description"]
    images = [image] if isinstance(image, bytes) else image
    assert [base64.b64decode(item["imageBase64"]) for item in received["images"]] == images
    assert received == post
    assert sum(p["id"] == post["id"] for p in feed) == 1


def test_posts_sync_both_directions_after_approval(peer_apps, photo_bytes):
    alice, bob, relay = prepare(peer_apps)
    # Larger than one production sync packet: exercises opaque chunk forwarding.
    image = [photo_bytes * 1000] + [photo_bytes + bytes([index]) for index in range(4)]
    first = alice.create_post("From Alice", image)
    second = bob.create_post("From Bob", photo_bytes)
    discover(alice, bob, relay)
    assert bob.get_feed() == [second]
    connect(alice, bob)
    wait_post(bob, first, image)
    wait_post(alice, second, photo_bytes)
    alice.sync()
    wait_synced(alice)
    wait_synced(bob)
    assert len(alice.get_feed()) == len(bob.get_feed()) == 2


def test_declined_connection_does_not_exchange_posts(peer_apps, photo_bytes):
    alice, bob, relay = prepare(peer_apps)
    alice.create_post("Private until approved", photo_bytes)
    discover(alice, bob, relay)
    alice.connect("bob")
    wait_until(bob.peers, lambda state: bool(state.get("incomingRequest")))
    bob.respond("alice", False)
    wait_until(alice.peers, lambda state: any(p["status"] == "failed" for p in state["peers"]))
    assert bob.get_feed() == []
    assert not bob.peers().get("incomingRequest")


def test_departure_clears_pending_approval(peer_apps):
    alice, bob, relay = prepare(peer_apps)
    discover(alice, bob, relay)
    alice.connect("bob")
    wait_until(bob.peers, lambda state: bool(state.get("incomingRequest")))
    relay.set_nearby("alice", "bob", False)
    for app in (alice, bob):
        wait_until(app.peers, lambda state: not state["peers"] and not state.get("incomingRequest"))
    discover(alice, bob, relay)
    connect(alice, bob)


def test_disconnected_posts_sync_after_reconnection(peer_apps, photo_bytes):
    alice, bob, relay = prepare(peer_apps)
    discover(alice, bob, relay)
    connect(alice, bob)
    relay.set_nearby("alice", "bob", False)
    for app in (alice, bob):
        wait_until(app.peers, lambda state: not state["peers"])
    post = alice.create_post("Written while apart", photo_bytes)
    assert bob.get_feed() == []
    discover(alice, bob, relay)
    # Existing connections catch up immediately without a manual request.
    wait_synced(alice)
    wait_synced(bob)
    wait_post(bob, post, photo_bytes)
    assert not bob.peers().get("incomingRequest")
