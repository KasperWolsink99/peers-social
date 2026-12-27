"""Exercise the same feed window and signed-post operations as the native lists."""

import time

import pytest

from test_deletions import connected, separate


def ids(window):
    return [post["id"] for post in window["posts"]]


def test_equal_time_pages_deletion_and_sort_restart(app, restart_app, photo_bytes):
    app.create_profile()
    timestamp = 1_700_000_000_000
    expected = sorted(
        (app.create_post_at(str(n), photo_bytes, timestamp)["id"] for n in range(23)),
        reverse=True,
    )
    first = app.feed_window()
    assert first["sort"] == "received"
    assert ids(first) == expected[:10]
    assert all(row["createdAt"] == row["receivedAt"] == timestamp for row in first["posts"])

    # Unloaded posts remain addressable through the same author and interaction checks.
    comment = app.add_comment(expected[-1], "Outside the window")
    app.toggle_like(expected[-1])
    app.delete_comment(comment["id"])
    assert app.feed_window() == first

    app.delete_post(expected.pop(9))
    assert ids(app.feed_window()) == expected[:10]
    assert ids(app.feed_window("more")) == expected[:20]
    assert ids(app.feed_window("more")) == expected
    assert ids(app.feed_window("more")) == expected

    created = app.feed_window("created")
    assert created["sort"] == "created"
    assert ids(created) == expected[:10]
    assert ids(app.feed_window("more")) == expected[:20]
    restart_app()
    assert app.feed_window() == created
    assert ids(app.feed_window("more")) == expected[:20]
    assert ids(app.feed_window("received")) == expected[:10]


def test_late_arrival_local_receipt_duplicate_and_deletion(peer_apps, photo_bytes):
    alice, bob, relay = connected(peer_apps)
    separate(alice, bob, relay)
    timestamp = 1_700_000_000_000
    remote = alice.create_post_at("Late delivery", photo_bytes, timestamp)
    local = [bob.create_post_at(str(n), photo_bytes, timestamp + n) for n in range(12, 0, -1)]
    local_ids = [post["id"] for post in local]
    assert ids(bob.feed_window()) == local_ids[:10]

    recipient = bob.get_profile()["id"]
    bundle = alice.export_bundle(recipient)
    assert "receivedAt" not in bundle["posts"][0]
    before = time.time() * 1000
    bob.import_bundle(bundle)
    received = bob.feed_window()
    assert ids(received) == [remote["id"], *local_ids[:9]]
    row = received["posts"][0]
    assert row["createdAt"] == timestamp
    assert before - 5000 <= row["receivedAt"] <= time.time() * 1000 + 5000
    assert alice.feed_window()["posts"][0]["receivedAt"] == timestamp
    assert all("receivedAt" not in p for p in bob.storage()["posts"])
    assert all("receivedAt" not in p for p in bob.export_bundle(alice.get_profile()["id"])["posts"])

    bob.import_bundle(bundle)
    assert bob.feed_window() == received
    assert ids(bob.feed_window("more")) == [remote["id"], *local_ids]
    assert ids(bob.feed_window("created")) == local_ids[:10]
    assert ids(bob.feed_window("more")) == [*local_ids, remote["id"]]
    assert bob.feed_window("received") == received

    alice.delete_post(remote["id"])
    bob.import_bundle(alice.export_bundle(recipient))
    assert ids(bob.feed_window()) == local_ids[:10]
    bob.import_bundle(bundle)
    assert ids(bob.feed_window("more")) == local_ids


def test_image_repair_keeps_first_receipt_across_restart(peer_apps, restart_without_image, gallery):
    alice, bob, relay = connected(peer_apps)
    separate(alice, bob, relay)
    post = alice.create_post("Repair gallery", gallery[:2])
    recipient = bob.get_profile()["id"]
    bob.import_bundle(alice.export_bundle(recipient))
    before = bob.feed_window()
    assert ids(before) == [post["id"]]
    missing = post["images"][1]["hash"]
    restart_without_image(bob, missing)
    assert not bob.image_exists(missing)
    assert bob.feed_window() == before
    repair = alice.export_bundle(recipient, bob.inventory())
    assert [image["hash"] for image in repair["images"]] == [missing]
    bob.import_bundle(repair)
    assert bob.image_exists(missing)
    assert bob.get_feed() == [post]
    assert bob.feed_window() == before


def test_invalid_feed_action_preserves_window(app):
    app.create_profile()
    before = app.feed_window()
    response = app.request("POST", "/test/feed", json={"action": "oldest"})
    assert app.expect(response, 400)["error"]["code"] == "invalid_json"
    assert app.feed_window() == before


def test_toggle_after_comment_on_unloaded_previously_liked_post(app, photo_bytes):
    app.create_profile()
    post = app.create_post_at("Older", photo_bytes, 1_700_000_000_000)
    for _ in range(3):
        app.toggle_like(post["id"])
    for n in range(10):
        app.create_post(str(n), photo_bytes)
    window = app.feed_window()
    assert post["id"] not in ids(window)

    app.add_comment(post["id"], "Off screen")
    response = app.request("POST", "/likes/toggle", json={"id": post["id"]})
    assert app.expect(response, 200) == {"liked": False}
    [like] = app.storage()["likes"]
    assert like["sequence"] == 4 and like["isLiked"] is False
    assert app.feed_window() == window


@pytest.mark.parametrize("refresh", ["showNew", "top"])
def test_arrivals_wait_while_reading_and_refresh_first_page(peer_apps, photo_bytes, refresh):
    alice, bob, relay = connected(peer_apps)
    separate(alice, bob, relay)
    timestamp = 1_700_000_000_000
    original = [bob.create_post_at(str(n), photo_bytes, timestamp + n)["id"] for n in range(12, 0, -1)]
    before = bob.feed_window("reading")
    assert ids(before) == original[:10] and not before["hasNewPosts"]

    # All older by creation, all newer by receipt. One notification covers the batch.
    arrivals = {alice.create_post_at(str(n), photo_bytes, timestamp - n)["id"] for n in range(12)}
    bob.import_bundle(alice.export_bundle(bob.get_profile()["id"]))
    assert bob.feed_window() == {**before, "hasNewPosts": True}
    bob.delete_post(original.pop(3))
    assert ids(bob.feed_window()) == original[:10]
    assert ids(bob.feed_window("more")) == original
    assert bob.feed_window()["hasNewPosts"]

    first = bob.feed_window(refresh)
    assert not first["hasNewPosts"]
    assert len(ids(first)) == 10 and set(ids(first)) <= arrivals
    assert len(ids(bob.feed_window("more"))) == 20
    full = ids(bob.feed_window("more"))
    assert len(full) == len(set(full)) == len(arrivals) + len(original)
    assert set(full[:12]) == arrivals and full[12:] == original


def test_created_order_defers_only_arrivals_inside_loaded_range(app, photo_bytes):
    app.create_profile()
    timestamp = 1_700_000_000_000
    for n in range(10):
        app.create_post_at(str(n), photo_bytes, timestamp + 2 * n)
    app.feed_window("created")
    before = app.feed_window("reading")
    older = app.create_post_at("Older", photo_bytes, timestamp - 1)
    assert app.feed_window() == before
    middle = app.create_post_at("Middle", photo_bytes, timestamp + 5)
    assert app.feed_window() == {**before, "hasNewPosts": True}
    app.delete_post(middle["id"])
    assert app.feed_window() == before
    assert ids(app.feed_window("more")) == [*ids(before), older["id"]]
    app.feed_window("top")
    latest = app.create_post_at("Latest", photo_bytes, timestamp + 20)
    assert ids(app.feed_window()) == [latest["id"], *ids(before)[:9]]


def fail_feed_read(app, action):
    before = app.feed_window("failNextRead")
    response = app.request("POST", "/test/feed", json={"action": action})
    error = app.expect(response, 500)["error"]
    assert error["code"] == "application_error"
    assert error["message"] == "Injected feed read failure"
    assert app.feed_window() == {**before, "canRetry": True}


def test_saved_post_survives_failed_refresh_without_duplicate(app, photo_bytes):
    app.create_profile()
    before = app.feed_window("failNextRead")
    post = app.create_post("Save once", photo_bytes)
    assert app.feed_window() == {**before, "canRetry": True}
    assert [row["id"] for row in app.storage()["posts"]] == [post["id"]]
    refreshed = app.feed_window("retry")
    assert not refreshed["canRetry"]
    assert ids(refreshed) == [post["id"]]
    assert [row["id"] for row in app.storage()["posts"]] == [post["id"]]


def test_retry_initial_feed_read_after_restart(app, restart_app, photo_bytes):
    app.create_profile()
    post = app.create_post("First page", photo_bytes)
    app.toggle_like(post["id"])
    app.add_comment(post["id"], "Must load together")
    expected = app.feed_window("failNextRead")
    assert expected["posts"][0]["commentCount"] == expected["posts"][0]["likeCount"] == 1
    restart_app()
    failed = app.feed_window()
    assert failed["posts"] == [] and failed["canRetry"]
    assert app.feed_window("retry") == expected


@pytest.mark.parametrize("delete_tail", [False, True])
def test_failed_append_retries_from_committed_cursor(app, photo_bytes, delete_tail):
    app.create_profile()
    expected = [app.create_post_at(str(n), photo_bytes, 1_700_000_000_000 + n)["id"]
                for n in range(21)]
    expected.reverse()
    app.toggle_like(expected[10])
    app.add_comment(expected[10], "Second page")
    assert ids(app.feed_window()) == expected[:10]
    fail_feed_read(app, "more")
    if delete_tail:
        app.delete_post(expected.pop(9))
        assert ids(app.feed_window()) == expected[:10]
    app.get_feed()  # Successful background-style refresh must leave pagination retry available.
    assert app.feed_window()["canRetry"]
    second = app.feed_window("retry")
    assert not second["canRetry"]
    assert ids(second) == expected[:20]
    liked = second["posts"][9 if delete_tail else 10]
    assert liked["likeCount"] == liked["commentCount"] == 1
    assert ids(app.feed_window("more")) == expected


@pytest.mark.parametrize("action", ["showNew", "top", "created"])
def test_failed_reset_keeps_pending_posts_until_retry(app, photo_bytes, action):
    app.create_profile()
    original = app.create_post_at("Original", photo_bytes, 1_700_000_000_000)
    app.feed_window("reading")
    pending = app.create_post_at("Pending", photo_bytes, 1_700_000_000_001)
    assert app.feed_window()["hasNewPosts"]
    fail_feed_read(app, action)
    app.get_feed()
    assert app.feed_window()["canRetry"]
    refreshed = app.feed_window("retry")
    assert not refreshed["canRetry"]
    assert refreshed["sort"] == ("created" if action == "created" else "received")
    assert not refreshed["hasNewPosts"]
    assert ids(refreshed) == [pending["id"], original["id"]]


def test_failed_sort_does_not_persist_preference(app, restart_app, photo_bytes):
    app.create_profile()
    app.create_post_at("Original", photo_bytes, 1_700_000_000_000)
    app.feed_window("reading")
    app.create_post_at("Pending", photo_bytes, 1_700_000_000_001)
    fail_feed_read(app, "created")
    restart_app()
    assert app.feed_window()["sort"] == "received"


def test_dismiss_failed_page_then_request_again(app, photo_bytes):
    app.create_profile()
    posts = [app.create_post_at(str(n), photo_bytes, 1_700_000_000_000 + n)["id"]
             for n in range(11)]
    first = app.feed_window()
    fail_feed_read(app, "more")
    assert app.feed_window("dismiss") == first
    page = app.feed_window("more")
    assert not page["canRetry"]
    assert ids(page) == posts[::-1]


def test_received_batch_preview_expansion_and_deletion(peer_apps, photo_bytes):
    alice, bob, relay = connected(peer_apps)
    separate(alice, bob, relay)
    timestamp = 1_700_000_000_000
    older = bob.create_post_at("Standalone", photo_bytes, timestamp)["id"]
    expected = [alice.create_post_at(str(n), photo_bytes, timestamp + n)["id"] for n in range(15, 0, -1)]
    recipient = bob.get_profile()["id"]
    bundle = alice.export_bundle(recipient)
    bob.import_bundle(bundle)
    first = bob.feed_window()
    preview = first["timeline"]
    batch = preview[0]["batchId"]
    assert batch and [card["id"] for card in preview] == expected[:3]
    assert all(card["batchId"] == batch and card["count"] == 15 and card["thumbnails"] == 3 for card in preview)
    bob.import_bundle(bundle)
    assert bob.feed_window() == first
    assert all("batchId" not in p and "syncBatchId" not in p for p in bob.storage()["posts"])
    assert all("batchId" not in p and "syncBatchId" not in p for p in bob.export_bundle(alice.get_profile()["id"])["posts"])

    assert [card["id"] for card in bob.feed_window("moreGroups")["timeline"]] == expected[:3] + [older]
    assert [card["id"] for card in bob.feed_window("expand", batch)["timeline"]] == expected[:13] + [older]
    assert [card["id"] for card in bob.feed_window("expand", batch)["timeline"]] == expected + [older]
    assert bob.feed_window("collapse", batch)["timeline"][:3] == preview
    created = bob.feed_window("created")["timeline"]
    assert [card["id"] for card in created] == expected[:10]
    assert all(not card["batchId"] for card in created)
    bob.feed_window("received")
    alice.delete_post(expected.pop(0))
    bob.import_bundle(alice.export_bundle(recipient))
    remaining = bob.feed_window()["timeline"]
    assert [card["id"] for card in remaining] == expected[:3]
    assert all(card["count"] == 14 and card["batchId"] == batch for card in remaining)
