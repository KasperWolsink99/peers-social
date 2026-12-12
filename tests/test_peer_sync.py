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


def wait_post(app, post):
    feed = wait_until(app.get_feed, lambda posts: any(p["id"] == post["id"] for p in posts))
    received = next(p for p in feed if p["id"] == post["id"])
    assert received["posterId"] == post["posterId"]
    assert received["description"] == post["description"]
    # Includes the author's exact encoded image bytes, in order.
    assert received == post
    assert sum(p["id"] == post["id"] for p in feed) == 1


def test_posts_sync_both_directions_after_approval(peer_apps, photo_bytes, gallery):
    alice, bob, relay = prepare(peer_apps)
    # Larger than one production sync packet: exercises opaque chunk forwarding.
    first = alice.create_post("From Alice", gallery)
    second = bob.create_post("From Bob", photo_bytes)
    discover(alice, bob, relay)
    assert bob.get_feed() == [second]
    connect(alice, bob)
    wait_post(bob, first)
    wait_post(alice, second)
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

    relay.set_nearby("bob", "charlie")
    wait_until(bob.peers, lambda s: any(p["endpointId"] == "charlie" for p in s["peers"]))
    bob.connect("charlie")
    wait_until(charlie.peers, lambda s: s.get("incomingRequest", {}).get("endpointId") == "bob")
    charlie.respond("bob", True)
    wait_synced(charlie)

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
