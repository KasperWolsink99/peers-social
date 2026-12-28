"""Shared application scenarios: platform lifecycle lives entirely in peer_apps."""

import base64
import json

from support.client import wait_until


def prepare(peer_apps, **alice_fields):
    alice, bob, relay = peer_apps
    alice.create_profile(username="alice", name="Alice", **alice_fields)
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
    assert messages[0][1] == "syncStart"
    offers = [(sender, fields) for sender, name, fields in messages if name == "syncOffer"]
    assert [fields["phase"] for _, fields in offers] == [0, 1, 2, 3]
    assert [fields["page"] for _, name, fields in messages if name == "syncAck"] == list(range(4))
    for _, fields in offers[:2]:
        assert {item["kind"] for item in fields["items"]} == {"profile", "connection"}
    for sender, post in (("alice", first), ("bob", second)):
        outgoing = [(name, fields) for source, name, fields in messages if source == sender]
        items = [item for name, fields in outgoing if name == "syncOffer" for item in fields["items"]]
        info = next(item for item in items if item["key"] == post["id"])
        assert info["hashes"] == [image["hash"] for image in post["images"]]
        assert "description" not in info
        records = [r for name, fields in outgoing if name == "syncRecords" for r in fields["records"]]
        assert [r["post"]["_0"]["id"] for r in records if "post" in r] == [post["id"]]
        assert "imageBase64" not in json.dumps(records)
        chunks = [fields for name, fields in outgoing if name == "syncImage"]
        for index, image in enumerate(post["images"]):
            parts = [part for part in chunks if part["image"] == index]
            assert parts[-1]["last"]
            assert b"".join(base64.b64decode(part["data"]) for part in parts) == base64.b64decode(image["imageBase64"])
    relay.capture_payloads("alice", "bob")
    alice.sync()
    wait_synced(alice)
    wait_synced(bob)
    repeat = list(sync_messages(relay.collected_payloads("alice", "bob")))
    assert any(name == "syncAck" for _, name, _ in repeat)
    assert all(not fields["indices"] for _, name, fields in repeat if name == "syncRequest")
    assert all(name not in ("syncImage", "syncFetch") for _, name, _ in repeat)
    assert len(alice.get_feed()) == len(bob.get_feed()) == 2


def test_post_limits_survive_default_changes_and_sync(peer_apps, gallery):
    alice, bob, relay = prepare(peer_apps, postVisibility=1)
    private = alice.create_post("Friends only", gallery[0])
    original = alice.storage()["posts"][0]
    alice.update_post_visibility(2)
    extended = alice.create_post("Friends of friends", gallery[1])
    alice.update_post_visibility(1)
    assert private["postVisibility"] == 1
    assert extended["postVisibility"] == 2
    signed = {p["id"]: p for p in alice.storage()["posts"]}
    assert signed[private["id"]] == original
    discover(alice, bob, relay)
    connect(alice, bob)
    for post in (private, extended):
        wait_post(bob, post)
    assert {p["id"]: p for p in bob.storage()["posts"]} == signed


def test_tampered_post_limit_rejects_post_media_and_interactions(peer_apps, photo_bytes):
    alice, bob, relay = prepare(peer_apps, postVisibility=1)
    discover(alice, bob, relay)
    connect(alice, bob)
    relay.set_nearby("alice", "bob", False)
    for app in (alice, bob):
        wait_until(app.peers, lambda state: not state["peers"])
    post = alice.create_post("Friends only", photo_bytes)
    alice.add_comment(post["id"], "Private reply")
    alice.toggle_like(post["id"])
    bundle = alice.export_bundle(bob.get_profile()["id"])
    bundle["posts"][0]["postVisibility"] = 2
    bob.import_bundle(bundle)
    state = bob.storage()
    assert state["posts"] == state["likes"] == state["comments"] == []
    assert not bob.image_exists(post["images"][0]["hash"])
    bundle["posts"][0]["postVisibility"] = 1
    bob.import_bundle(bundle)
    wait_post(bob, post)


def test_new_two_hop_peer_receives_older_post_after_default_reduction(three_peer_apps, gallery):
    alice, bob, charlie, relay = three_peer_apps
    alice.create_profile(postVisibility=2)
    bob.create_profile(username="bob", name="Bob")
    charlie.create_profile(username="charlie", name="Charlie")
    wait_until(relay.registered, lambda endpoints: endpoints == {"alice", "bob", "charlie"})

    older = alice.create_post("Friends of friends", gallery[0])
    reply = alice.add_comment(older["id"], "Shared reply")
    alice.toggle_like(older["id"])
    alice.toggle_like(older["id"], reply["id"])
    assert alice.update_post_visibility(1)["postVisibility"] == 1
    newer = alice.create_post("Friends only", gallery[1])
    private_reply = alice.add_comment(newer["id"], "Private reply")
    alice.toggle_like(newer["id"], private_reply["id"])
    alice.toggle_like(newer["id"])

    discover(alice, bob, relay)
    connect(alice, bob)
    wait_post(bob, older)
    wait_post(bob, newer)
    local = bob.storage()
    assert {like.get("commentId") for like in local["likes"]} == {None, reply["id"], private_reply["id"]}
    for field in ("comments", "likes"):
        assert {item["postId"] for item in local[field]} == {older["id"], newer["id"]}

    # Charlie first meets Bob after Alice has left, so only Bob can supply the post.
    relay.set_nearby("alice", "bob", False)
    wait_until(bob.peers, lambda state: not state["peers"])
    relay.set_nearby("bob", "charlie")
    wait_until(bob.peers, lambda s: any(p["endpointId"] == "charlie" for p in s["peers"]))
    bob.connect("charlie")
    wait_until(charlie.peers, lambda s: s.get("incomingRequest", {}).get("endpointId") == "bob")
    charlie.respond("bob", True)
    wait_synced(charlie)

    assert charlie.get_feed() == [older]
    # Forwarding preserves the signed post, while receipt identity is local.
    upstream = next(row for row in bob.feed_window()["posts"] if row["id"] == older["id"])
    downstream = charlie.feed_window()["posts"][0]
    assert upstream["batchId"] and downstream["batchId"] and upstream["batchId"] != downstream["batchId"]
    received = charlie.storage()
    assert [p["id"] for p in received["posts"]] == [older["id"]]
    assert received["comments"] == [reply]
    assert received["likes"] == [like for like in local["likes"] if like["postId"] == older["id"]]
    assert not charlie.image_exists(newer["images"][0]["hash"])


def test_two_hop_profile_photo_and_friends_only_post(three_peer_apps, photo_bytes):
    alice, bob, charlie, relay = three_peer_apps
    author = alice.create_profile(postVisibility=1, imageBase64=base64.b64encode(photo_bytes).decode())
    bob.create_profile(username="bob", name="Bob")
    recipient = charlie.create_profile(username="charlie", name="Charlie")
    wait_until(relay.registered, lambda endpoints: endpoints == {"alice", "bob", "charlie"})
    post = alice.create_post("Direct friends only", photo_bytes)
    alice.update_post_visibility(2)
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
    items = [item for name, fields in outgoing if name == "syncOffer" and fields["phase"] >= 2
             for item in fields["items"]]
    assert any(item["kind"] == "photo" and item["key"] == author["id"] for item in items)
    assert {item["kind"] for item in items} <= {"photo", "deletion"}
    assert post["id"] not in json.dumps(outgoing)
    assert post["images"][0]["hash"] not in json.dumps(outgoing)
    records = [r for name, fields in outgoing if name == "syncRecords" for r in fields["records"]]
    assert all(not ({"post", "comment", "like"} & r.keys()) for r in records)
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


def test_record_pages_and_shared_image_deduplication(peer_apps, photo_bytes):
    alice, bob, relay = prepare(peer_apps)
    first = alice.create_post("Shared photo", photo_bytes)
    second = alice.create_post("Same photo", photo_bytes)
    comments = [alice.add_comment(first["id"], f"Comment {index}") for index in range(35)]
    target = comments[0]["id"]
    alice.toggle_like(first["id"], target)
    relay.capture_payloads("alice", "bob")
    discover(alice, bob, relay)
    connect(alice, bob)
    wait_post(bob, first)
    wait_post(bob, second)
    received = bob.storage()
    assert len(received["comments"]) == 35
    [like] = received["likes"]
    assert like["commentId"] == target and like["isLiked"]
    assert received["likes"] == alice.storage()["likes"]
    packets = relay.collected_payloads("alice", "bob")
    assert all(json.loads(base64.b64decode(data))["count"] <= 16 for _, data in packets)
    messages = list(sync_messages(packets))
    pages = [fields for sender, name, fields in messages
             if sender == "alice" and name == "syncOffer" and fields["phase"] >= 2]
    assert len(pages) >= 2 and pages[-1]["last"]
    assert all(0 < len(page["items"]) <= 32 for page in pages)
    assert sum(name == "syncImage" and fields["last"] for _, name, fields in messages) == 1
    for page in pages:
        assert [name for _, name, fields in messages if fields.get("page") == page["page"]
                and name not in ("syncFetch", "syncImage")] == [
                    "syncOffer", "syncRequest", "syncRecords", "syncAck"]

    alice.toggle_like(first["id"], target)
    alice.sync()
    [unlike] = alice.storage()["likes"]
    assert not unlike["isLiked"] and unlike["sequence"] == like["sequence"] + 1
    wait_until(bob.storage, lambda state: state["likes"] == [unlike])


def test_interrupted_gallery_reuses_completed_images(peer_apps, gallery):
    alice, bob, relay = prepare(peer_apps)
    discover(alice, bob, relay)
    connect(alice, bob)
    relay.hold_payloads("alice", "bob")
    post = alice.create_post("Interrupted gallery", gallery)
    alice.sync()
    forwarded = []

    def step():
        forwarded.extend(relay.step_payloads("alice", "bob"))
        return [(name, fields.get("image")) for _, name, fields in sync_messages(forwarded)]

    # Bob asks for the second image only after the first has been verified and staged.
    wait_until(step, lambda events: ("syncFetch", 1) in events)
    relay.set_nearby("alice", "bob", False)
    for app in (alice, bob):
        wait_until(app.peers, lambda state: not state["peers"])
    assert bob.get_feed() == []
    relay.capture_payloads("alice", "bob")
    discover(alice, bob, relay)
    wait_post(bob, post)
    wait_synced(alice)
    wait_synced(bob)
    messages = list(sync_messages(relay.collected_payloads("alice", "bob")))
    assert [fields["image"] for sender, name, fields in messages
            if sender == "bob" and name == "syncFetch" and fields["offset"] == 0] == [1, 2, 3, 4]


def test_oversized_signed_fields_are_not_trimmed_or_allowed_to_block_other_records(peer_apps, gallery):
    alice, bob, relay = prepare(peer_apps)
    discover(alice, bob, relay)
    connect(alice, bob)
    relay.set_nearby("alice", "bob", False)
    for app in (alice, bob):
        wait_until(app.peers, lambda state: not state["peers"])

    first = alice.create_post("🌍" * 1000, gallery[0])
    second = alice.create_post("Keep this post", gallery[1])
    comment = alice.add_comment(second["id"], "🌍" * 500)
    keep = alice.add_comment(second["id"], "Keep this comment")
    bundle = alice.export_bundle(bob.get_profile()["id"])
    # Trimming before signature verification would make these signatures valid again.
    next(p for p in bundle["posts"] if p["id"] == first["id"])["description"] += " "
    next(c for c in bundle["comments"] if c["id"] == comment["id"])["body"] += " "
    bob.import_bundle(bundle)
    assert bob.get_feed() == [second]
    assert not bob.image_exists(first["images"][0]["hash"])
    assert bob.storage()["comments"] == [keep]

    bob.import_bundle(alice.export_bundle(bob.get_profile()["id"]))
    wait_post(bob, first)
    assert comment in bob.storage()["comments"]


def test_interrupted_sync_keeps_one_feed_batch_until_success(peer_apps, gallery):
    alice, bob, relay = prepare(peer_apps)
    discover(alice, bob, relay)
    connect(alice, bob)
    relay.set_nearby("alice", "bob", False)
    for app in (alice, bob):
        wait_until(app.peers, lambda state: not state["peers"])
    posts = [alice.create_post(str(n), picture) for n, picture in enumerate(gallery[:4])]
    relay.hold_payloads("alice", "bob")
    discover(alice, bob, relay)

    def advance():
        relay.step_payloads("alice", "bob")
        return bob.feed_window()["posts"]

    # Distinct images require separate fetches, so the first post is durable
    # while the next is still waiting for its bytes.
    partial = wait_until(advance, lambda rows: 0 < len(rows) < len(posts))
    batch = partial[0]["batchId"]
    assert batch
    before = bob.feed_window("reading")
    relay.set_nearby("alice", "bob", False)
    for app in (alice, bob):
        wait_until(app.peers, lambda state: not state["peers"])
    discover(alice, bob, relay)
    wait_until(bob.storage, lambda state: len(state["posts"]) == 4)
    wait_synced(bob)
    wait_synced(alice)
    deferred = bob.feed_window()
    assert deferred["hasNewPosts"] and deferred["timeline"] == before["timeline"]
    window = bob.feed_window("showNew")
    assert {row["batchId"] for row in window["posts"]} == {batch}
    assert len(window["timeline"]) == 3
    assert window["timeline"][0]["count"] == 4
    assert window["timeline"][0]["thumbnails"] == 1

    later = alice.create_post("Next sync", gallery[4])
    alice.sync()
    wait_post(bob, later)
    newest = bob.feed_window()["posts"][0]
    assert newest["id"] == later["id"]
    assert newest["batchId"] and newest["batchId"] != batch


def test_activity_groups_receipts_across_syncs_and_removes_retracted_interactions(peer_apps, photo_bytes):
    alice, bob, relay = prepare(peer_apps)
    original = alice.create_post("My post", photo_bytes)
    discover(alice, bob, relay)
    connect(alice, bob)
    wait_post(bob, original)
    assert alice.activity() == {"items": [], "unseen": False}

    def post_group(count):
        return {"kind": "post", "count": count}

    def expect_items(items, unseen=True):
        wait_until(alice.activity, lambda state: state == {"items": items, "unseen": unseen})

    first = bob.create_post("First", photo_bytes)
    bob.sync()
    wait_post(alice, first)
    expect_items([post_group(1)])
    bob.add_comment(first["id"], "On my own post")
    second = bob.create_post("Second", photo_bytes)
    bob.sync()
    wait_post(alice, second)
    expect_items([post_group(2)])
    assert not alice.activity("visit")["unseen"]
    assert not alice.activity("feed")["unseen"]

    third = bob.create_post("Third", photo_bytes)
    bob.sync()
    wait_post(alice, third)
    posts = [post_group(1), post_group(2)]
    expect_items(posts)
    alice.activity("visit")
    bob.toggle_like(original["id"])
    like = {"kind": "like", "count": 1}
    bob.sync()
    expect_items([like, *posts])
    reply = bob.add_comment(original["id"], "A reply")
    bob.sync()
    expect_items([{"kind": "comment", "count": 1}, like, *posts])
    assert not alice.activity("visit")["unseen"]
    bob.toggle_like(original["id"])
    bob.delete_comment(reply["id"])
    bob.sync()
    expect_items(posts, unseen=False)
    bob.delete_post(first["id"])
    bob.sync()
    expect_items([post_group(1), post_group(1)], unseen=False)
