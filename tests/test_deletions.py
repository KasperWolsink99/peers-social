"""Deletion business scenarios through the shared application HTTP contract."""
import copy
import time

import pytest

from support.client import wait_until
from test_peer_sync import prepare, discover, connect, wait_post, wait_synced


def populated_post(app, image, description="Delete me"):
    post = app.create_post(description, image)
    comment = app.add_comment(post["id"], "A comment")
    app.toggle_like(post["id"])
    return post, comment


def tombstone(state, kind, entity_id):
    matches = [d for d in state["deletions"] if d["entityKind"] == kind and d["entityId"] == entity_id]
    assert len(matches) == 1, state
    assert state["validDeletionSignatures"] is True
    assert type(matches[0]["deletedAt"]) is int
    return matches[0]


def assert_post_removed(app, post):
    state = app.storage()
    assert all(p["id"] != post["id"] for p in state["posts"])
    assert all(c["postId"] != post["id"] for c in state["comments"])
    assert all(like["postId"] != post["id"] for like in state["likes"])
    assert all(not app.image_exists(image["hash"]) for image in post["images"])
    assert all(p["id"] != post["id"] for p in app.get_feed())
    deletion = tombstone(state, "post", post["id"])
    assert deletion["authorId"] == post["posterId"]
    return deletion


def assert_comment_removed(app, post, comment):
    state = app.storage()
    assert all(c["id"] != comment["id"] for c in state["comments"])
    assert any(p["id"] == post["id"] for p in state["posts"])
    assert app.image_exists(post["images"][0]["hash"])
    deletion = tombstone(state, "comment", comment["id"])
    assert deletion["authorId"] == comment["authorId"]
    return deletion


@pytest.mark.parametrize("count", [1, 5])
def test_author_deletes_post_and_all_associated_content(app, photo_bytes, gallery, count):
    app.create_profile()
    post, _ = populated_post(app, gallery[:count])
    survivor, _ = populated_post(app, photo_bytes, "Keep me")
    before = app.storage()
    assert len(before["posts"]) == len(before["comments"]) == len(before["likes"]) == 2
    assert app.image_exists(post["images"][0]["hash"])
    started = time.time() * 1000
    app.delete_post(post["id"])
    deletion = assert_post_removed(app, post)
    assert started - 5000 <= deletion["deletedAt"] <= time.time() * 1000 + 5000
    after = app.storage()
    for collection, key in (("posts", "id"), ("comments", "postId"), ("likes", "postId")):
        assert after[collection] == [row for row in before[collection] if row[key] == survivor["id"]]
    assert app.get_feed() == [survivor]
    assert app.image_exists(survivor["images"][0]["hash"])
    assert len(after["deletions"]) == 1


def test_author_deletes_only_the_selected_comment(app, photo_bytes):
    app.create_profile()
    post, comment = populated_post(app, photo_bytes)
    survivor = app.add_comment(post["id"], "Keep this comment")
    before = app.storage()
    started = time.time() * 1000
    app.delete_comment(comment["id"])
    deletion = assert_comment_removed(app, post, comment)
    assert started - 5000 <= deletion["deletedAt"] <= time.time() * 1000 + 5000
    after = app.storage()
    assert after["comments"] == [survivor]
    assert after["posts"] == before["posts"]
    assert after["likes"] == before["likes"]
    assert app.get_feed() == [post]
    assert len(after["deletions"]) == 1


def connected(peer_apps):
    alice, bob, relay = prepare(peer_apps)
    discover(alice, bob, relay)
    connect(alice, bob)
    return alice, bob, relay


def separate(alice, bob, relay):
    relay.set_nearby("alice", "bob", False)
    for app in (alice, bob):
        wait_until(app.peers, lambda state: not state["peers"])


def sync_again(alice, bob):
    # Wait for the previous exchange to finish before requesting another one;
    # production ignores explicit requests while a sync is already in flight.
    for app in (alice, bob):
        wait_until(app.peers, lambda state: bool(state["peers"]) and all(
            p["status"] == "connected" for p in state["peers"]))
    previous = [{p["profileId"]: p.get("lastSyncAt") for p in app.peers()["peers"]}
                for app in (alice, bob)]
    alice.sync()
    for app, dates in zip((alice, bob), previous):
        wait_until(app.peers, lambda state: bool(state["peers"]) and all(
            p["status"] == "connected" and p.get("lastSyncAt", 0) > (dates.get(p["profileId"]) or 0)
            for p in state["peers"]))


def wait_content(app, post, comment):
    wait_until(app.storage, lambda s: any(c["id"] == comment["id"] for c in s["comments"])
               and any(like["postId"] == post["id"] for like in s["likes"]))


def delete(app, kind, post, comment):
    if kind == "post":
        app.delete_post(post["id"])
    else:
        app.delete_comment(comment["id"])


def assert_removed(app, kind, post, comment):
    if kind == "post":
        return assert_post_removed(app, post)
    return assert_comment_removed(app, post, comment)


@pytest.mark.parametrize("kind", ["post", "comment"])
def test_user_cannot_delete_another_authors_content(peer_apps, photo_bytes, kind):
    alice, bob, _ = connected(peer_apps)
    post, comment = populated_post(alice, photo_bytes)
    alice.sync()
    wait_post(bob, post)
    wait_content(bob, post, comment)
    before = bob.storage()
    entity = post if kind == "post" else comment
    response = bob.request("POST", f"/{kind}s/delete", json={"id": entity["id"]})
    assert bob.expect(response, 409)["error"]["code"] == "not_author"
    assert bob.storage() == before
    assert alice.storage()["deletions"] == []
    assert bob.image_exists(post["images"][0]["hash"])


@pytest.mark.parametrize("kind", ["post", "comment"])
def test_deletion_propagates_and_repeated_sync_is_harmless(peer_apps, gallery, kind):
    alice, bob, _ = connected(peer_apps)
    post, comment = populated_post(alice, gallery)
    alice.sync()
    wait_post(bob, post)
    wait_content(bob, post, comment)
    delete(alice, kind, post, comment)
    sync_again(alice, bob)
    entity_id = (post if kind == "post" else comment)["id"]
    wait_until(bob.storage, lambda s: any(d["entityId"] == entity_id for d in s["deletions"]))
    expected = assert_removed(alice, kind, post, comment)
    assert assert_removed(bob, kind, post, comment) == expected
    if kind == "comment":
        assert bob.storage()["likes"] == alice.storage()["likes"]
    # A receiver must advertise the tombstone for onward propagation.
    forwarded = bob.export_bundle(alice.get_profile()["id"])
    assert expected in forwarded["deletions"]
    before = bob.storage()
    sync_again(alice, bob)
    assert bob.storage() == before
    assert_removed(bob, kind, post, comment)


@pytest.mark.parametrize("kind", ["post", "comment"])
def test_offline_peer_cannot_restore_deleted_content(peer_apps, photo_bytes, kind):
    alice, bob, relay = connected(peer_apps)
    post, comment = populated_post(alice, photo_bytes)
    alice.sync()
    wait_post(bob, post)
    wait_content(bob, post, comment)
    stale = bob.export_bundle(alice.get_profile()["id"])
    assert stale["posts"] and stale["images"] and stale["comments"] and stale["likes"]
    separate(alice, bob, relay)
    delete(alice, kind, post, comment)
    # Explicit delivery ensures reconciliation cannot merely avoid sending stale data.
    alice.import_bundle(stale)
    expected = assert_removed(alice, kind, post, comment)
    discover(alice, bob, relay)
    wait_until(bob.storage, lambda s: expected in s["deletions"])
    assert assert_removed(bob, kind, post, comment) == expected
    bob.import_bundle(stale)
    assert_removed(bob, kind, post, comment)


@pytest.mark.parametrize("kind", ["post", "comment"])
def test_deletion_received_before_content_prevents_later_insertion(peer_apps, photo_bytes, kind):
    alice, bob, relay = connected(peer_apps)
    separate(alice, bob, relay)
    post, comment = populated_post(alice, photo_bytes)
    stale = alice.export_bundle(bob.get_profile()["id"])
    delete(alice, kind, post, comment)
    deletion_bundle = alice.export_bundle(bob.get_profile()["id"])
    # Deliver only the deletion first, even for comments whose post remains live.
    for field in ("posts", "images", "likes", "comments"):
        deletion_bundle[field] = []
    assert bob.storage()["posts"] == []
    bob.import_bundle(deletion_bundle)
    assert bob.storage()["posts"] == []
    bob.import_bundle(stale)
    expected = assert_removed(alice, kind, post, comment)
    assert assert_removed(bob, kind, post, comment) == expected
    if kind == "comment":
        assert len(bob.storage()["likes"]) == 1


@pytest.mark.parametrize("kind", ["post", "comment"])
@pytest.mark.parametrize("field", ["entityId", "authorId", "deletedAt"])
def test_tampered_deletion_cannot_remove_or_suppress_content(peer_apps, photo_bytes, kind, field):
    alice, bob, relay = connected(peer_apps)
    separate(alice, bob, relay)
    post, comment = populated_post(alice, photo_bytes)
    target, target_comment = populated_post(alice, photo_bytes, "Unrelated target")
    live = alice.export_bundle(bob.get_profile()["id"])
    delete(alice, kind, post, comment)
    forged = alice.export_bundle(bob.get_profile()["id"])
    for collection in ("posts", "images", "comments", "likes"):
        forged[collection] = []
    deletion = forged["deletions"][0]
    if field == "entityId":
        deletion[field] = (target if kind == "post" else target_comment)["id"]
    elif field == "authorId":
        deletion[field] = bob.get_profile()["id"]
    else:
        deletion[field] += 60_000
    bob.import_bundle(forged)  # Before content: cannot poison future insertion.
    assert bob.storage()["deletions"] == []
    bob.import_bundle(live)
    before = bob.storage()
    assert len(before["posts"]) == len(before["comments"]) == len(before["likes"]) == 2
    bob.import_bundle(copy.deepcopy(forged))  # After content: cannot delete it.
    assert bob.storage() == before
    assert bob.image_exists(post["images"][0]["hash"]) and bob.image_exists(target["images"][0]["hash"])
    assert len(bob.get_feed()) == 2


@pytest.mark.parametrize("kind", ["post", "comment"])
def test_peer_relays_deletion_without_the_author_present(three_peer_apps, photo_bytes, kind):
    alice, bob, charlie, relay = three_peer_apps
    for name, app in (("alice", alice), ("bob", bob), ("charlie", charlie)):
        app.create_profile(username=name, name=name.title(), postVisibility=2)
    wait_until(relay.registered, lambda endpoints: endpoints == {"alice", "bob", "charlie"})
    post, comment = populated_post(alice, photo_bytes)
    discover(alice, bob, relay)
    connect(alice, bob)
    wait_content(bob, post, comment)
    relay.set_nearby("bob", "charlie")
    wait_until(bob.peers, lambda s: any(p["endpointId"] == "charlie" for p in s["peers"]))
    bob.connect("charlie")
    wait_until(charlie.peers, lambda s: s.get("incomingRequest", {}).get("endpointId") == "bob")
    charlie.respond("bob", True)
    wait_post(charlie, post)
    wait_content(charlie, post, comment)
    # Charlie goes offline before the author deletes anything.
    relay.set_nearby("bob", "charlie", False)
    wait_until(charlie.peers, lambda s: not s["peers"])
    delete(alice, kind, post, comment)
    sync_again(alice, bob)
    expected = assert_removed(alice, kind, post, comment)
    wait_until(bob.storage, lambda s: expected in s["deletions"])
    separate(alice, bob, relay)
    relay.set_nearby("bob", "charlie")
    wait_until(bob.peers, lambda s: any(p["endpointId"] == "charlie" for p in s["peers"]))
    wait_until(charlie.storage, lambda s: expected in s["deletions"])
    assert assert_removed(charlie, kind, post, comment) == expected
    assert alice.peers()["peers"] == []


@pytest.mark.parametrize("sync_timing", [dict(debounce=120, maximum_wait=120, fallback=120)], indirect=True)
def test_comment_deletion_propagates_after_default_reduction(three_peer_apps, gallery):
    alice, bob, charlie, relay = three_peer_apps
    alice.create_profile(postVisibility=2)
    bob.create_profile(username="bob", name="Bob")
    recipient = charlie.create_profile(username="charlie", name="Charlie")
    wait_until(relay.registered, lambda endpoints: endpoints == {"alice", "bob", "charlie"})
    post = alice.create_post("Visible to friends of friends", gallery[0])
    discover(alice, bob, relay)
    connect(alice, bob)
    relay.set_nearby("bob", "charlie")
    wait_until(bob.peers, lambda s: any(p["endpointId"] == "charlie" for p in s["peers"]))
    bob.connect("charlie")
    wait_until(charlie.peers, lambda s: s.get("incomingRequest", {}).get("endpointId") == "bob")
    charlie.respond("bob", True)
    wait_post(charlie, post)
    wait_synced(charlie)
    comment = charlie.add_comment(post["id"], "Nice photo!")
    charlie.sync()
    wait_until(bob.storage, lambda s: any(c["id"] == comment["id"] for c in s["comments"]))
    wait_synced(charlie)

    relay.set_nearby("bob", "charlie", False)
    wait_until(charlie.peers, lambda s: not s["peers"])
    wait_until(bob.peers, lambda s: [p["endpointId"] for p in s["peers"]] == ["alice"])
    charlie.delete_comment(comment["id"])
    expected = assert_comment_removed(charlie, post, comment)
    assert alice.update_post_visibility(1)["postVisibility"] == 1
    private, _ = populated_post(alice, gallery[1], "New friends-only post")
    sync_again(alice, bob)
    wait_post(bob, private)
    wait_post(bob, post)
    # Bob still offers the original post and stale comment at two hops.
    assert [p["id"] for p in bob.export_bundle(recipient["id"])["posts"]] == [post["id"]]
    assert any(c["id"] == comment["id"] for c in bob.storage()["comments"])
    separate(alice, bob, relay)

    relay.set_nearby("bob", "charlie")
    wait_until(bob.storage, lambda s: expected in s["deletions"])
    assert charlie.get_feed() == [post]
    wait_synced(bob)
    wait_synced(charlie)
    assert assert_comment_removed(bob, post, comment) == expected
    wait_post(bob, post)

    sync_again(bob, charlie)
    assert assert_comment_removed(bob, post, comment) == expected
    assert charlie.get_feed() == [post]
    state = charlie.storage()
    assert [p["id"] for p in state["posts"]] == [post["id"]]
    assert state["comments"] == state["likes"] == []
    assert not charlie.image_exists(private["images"][0]["hash"])
    wait_post(bob, post)
