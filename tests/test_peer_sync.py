"""Shared application scenarios: platform lifecycle lives entirely in peer_apps."""

import base64
import json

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


def wait_post(app, post):
    feed = wait_until(app.get_feed, lambda posts: any(p["id"] == post["id"] for p in posts))
    received = next(p for p in feed if p["id"] == post["id"])
    assert received["posterId"] == post["posterId"]
    assert received["description"] == post["description"]
    # Includes the author's exact encoded image bytes, in order.
    assert received == post
    assert sum(p["id"] == post["id"] for p in feed) == 1


def sync_messages(payloads):
    """Reassemble captured production packets outside the opaque relay."""
    transfers = {}
    for sender, data in payloads:
        packet = json.loads(base64.b64decode(data))
        key = sender, packet["transferId"]
        chunks = transfers.setdefault(key, {})
        chunks[packet["index"]] = base64.b64decode(packet["data"])
        if len(chunks) == packet["count"]:
            message = json.loads(b"".join(chunks[i] for i in range(len(chunks))))
            del transfers[key]
            name, fields = next(iter(message.items()))
            if name.startswith("sync"):
                yield sender, name, fields


def test_posts_sync_both_directions_after_approval(peer_apps, photo_bytes, gallery):
    alice, bob, relay = prepare(peer_apps)
    # Larger than one production sync packet: exercises opaque chunk forwarding.
    first = alice.create_post("From Alice", gallery)
    second = bob.create_post("From Bob", photo_bytes)
    relay.capture_payloads("alice", "bob")
    discover(alice, bob, relay)
    assert bob.get_feed() == [second]
    connect(alice, bob)
    wait_post(bob, first)
    wait_post(alice, second)
    messages = list(sync_messages(relay.collected_payloads("alice", "bob")))
    assert [name for _, name, _ in messages[:8]] == [
        "syncInventory", "syncGraphResponse", "syncGraphComplete", "syncContentInventory",
        "syncContentInventory", "syncContent", "syncBundle", "syncCompleted",
    ]
    for sender, name, fields in messages[:2]:
        inventory = fields["inventory"]
        assert inventory["profiles"] and inventory["connections"]
        for field in ("posts", "images", "likes", "comments", "profilePhotos", "deletions"):
            assert not inventory[field]
    assert {sender for sender, _, _ in messages[3:5]} == {"alice", "bob"}
    for sender, _, fields in messages[3:5]:
        assert "bundle" not in fields
        post = first if sender == "alice" else second
        assert fields["inventory"]["posts"] == [post["id"]]
        assert set(fields["inventory"]["images"]) == {image["hash"] for image in post["images"]}
    for _, _, fields in messages[5:7]:
        assert "inventory" not in fields
    alice.sync()
    wait_synced(alice)
    wait_synced(bob)
    assert len(alice.get_feed()) == len(bob.get_feed()) == 2


def test_two_hop_profile_photo_and_friends_only_post(three_peer_apps, photo_bytes):
    alice, bob, charlie, relay = three_peer_apps
    author = alice.create_profile(postVisibility=1, imageBase64=base64.b64encode(photo_bytes).decode())
    bob.create_profile(username="bob", name="Bob")
    recipient = charlie.create_profile(username="charlie", name="Charlie")
    wait_until(relay.registered, lambda endpoints: endpoints == {"alice", "bob", "charlie"})
    post = alice.create_post("Direct friends only", photo_bytes)
    discover(alice, bob, relay)
    connect(alice, bob)
    wait_post(bob, post)
    bob.toggle_like(post["id"])
    bob.add_comment(post["id"], "Private reply")
    removed = bob.add_comment(post["id"], "Removed reply")
    bob.delete_comment(removed["id"])
    local = bob.inventory()
    assert all(local[field] for field in ("posts", "images", "likes", "comments", "deletions"))

    relay.capture_payloads("bob", "charlie")
    relay.set_nearby("bob", "charlie")
    wait_until(bob.peers, lambda s: any(p["endpointId"] == "charlie" for p in s["peers"]))
    bob.connect("charlie")
    wait_until(charlie.peers, lambda s: s.get("incomingRequest", {}).get("endpointId") == "bob")
    charlie.respond("bob", True)
    wait_synced(charlie)

    messages = list(sync_messages(relay.collected_payloads("bob", "charlie")))
    outgoing = [(name, fields) for sender, name, fields in messages if sender == "bob"]
    inventory = next(fields["inventory"] for name, fields in outgoing
                     if name == "syncContentInventory")
    assert author["id"] in inventory["profilePhotos"]
    for field in ("posts", "images", "comments"):
        assert set(inventory[field]) == set(local[field])
    for field in ("likes", "deletions"):
        assert inventory[field] == local[field]
    bundle = next(fields["bundle"] for name, fields in outgoing if name in ("syncContent", "syncBundle"))
    for field in ("posts", "images", "likes", "comments"):
        assert not bundle[field]
    assert any(d["entityId"] == removed["id"] for d in charlie.storage()["deletions"])
    assert author["id"] in charlie.inventory()["profilePhotos"]
    assert bob.export_bundle(recipient["id"])["posts"] == []
    assert charlie.storage()["posts"] == []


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
    wait_post(bob, post)
    assert not bob.peers().get("incomingRequest")
