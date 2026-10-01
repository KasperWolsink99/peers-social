import base64
import time

import pytest


def test_new_profile_has_empty_feed(app):
    app.create_profile()
    assert app.get_feed() == []


def test_created_post_round_trips_through_persisted_feed(app, photo_bytes):
    profile = app.create_profile()
    before = time.time() * 1000
    created = app.create_post("Hello 🌍", photo_bytes)
    after = time.time() * 1000
    assert isinstance(created["id"], str) and created["id"]
    assert isinstance(created["imageId"], str) and created["imageId"]
    assert created["posterId"] == profile["id"]
    assert created["description"] == "Hello 🌍"
    assert base64.b64decode(created["imageBase64"], validate=True) == photo_bytes
    # Simulator and runner use the host clock. Allow small clock/encoding skew,
    # while catching accidental seconds or Swift-reference-epoch timestamps.
    assert type(created["createdAt"]) is int
    assert before - 5000 <= created["createdAt"] <= after + 5000
    assert app.get_feed() == [created]
    assert app.get_feed() == [created]  # Reading must not duplicate or consume posts.


def test_post_description_is_trimmed(app, photo_bytes):
    app.create_profile()
    created = app.create_post("  Hello\n", photo_bytes)
    assert created["description"] == "Hello"
    assert app.get_feed()[0]["description"] == "Hello"


def test_multiple_posts_appear_exactly_once(app, photo_bytes):
    app.create_profile()
    created = [app.create_post(text, photo_bytes) for text in ["First", "Second", "Third"]]
    assert len({post["id"] for post in created}) == 3
    assert len({post["imageId"] for post in created}) == 3
    feed = app.get_feed()
    assert len(feed) == 3
    assert {post["id"]: post for post in feed} == {post["id"]: post for post in created}
    # Ties are allowed: the contract doesn't specify ordering between equal times.
    dates = [post["createdAt"] for post in feed]
    assert dates == sorted(dates, reverse=True)


@pytest.mark.parametrize("visibility", [1, 2, 3])
def test_own_posts_are_visible_at_each_visibility(app, photo_bytes, visibility):
    app.create_profile(postVisibility=visibility)
    created = app.create_post("My post", photo_bytes)
    assert app.get_feed() == [created]


def test_feed_requires_profile(app):
    assert app.expect(app.request("GET", "/feed"), 409)["error"]["code"] == "profile_required"


def test_post_requires_profile_and_rejection_does_not_create_a_post(app, photo_bytes):
    response = app.request("POST", "/posts", json={
        "description": "Should not be saved",
        "imageBase64": base64.b64encode(photo_bytes).decode("ascii"),
    })
    assert app.expect(response, 409)["error"]["code"] == "profile_required"
    app.create_profile()
    assert app.get_feed() == []
