import base64
import hashlib
import time
from io import BytesIO

import pytest
from PIL import Image

from support.client import POST_FRAME, center_crop


def test_new_profile_has_empty_feed(app):
    app.create_profile()
    assert app.get_feed() == []


@pytest.mark.parametrize("count", range(1, 6))
def test_created_post_round_trips_through_persisted_feed(app, gallery, count):
    profile = app.create_profile()
    before = time.time() * 1000
    images = gallery[:count]
    created = app.create_post("Hello 🌍", images)
    after = time.time() * 1000
    assert isinstance(created["id"], str) and created["id"]
    assert len(created["images"]) == count
    assert len({image["hash"] for image in created["images"]}) == count
    assert created["posterId"] == profile["id"]
    assert created["description"] == "Hello 🌍"
    for image, original in zip(created["images"], images, strict=True):
        with Image.open(BytesIO(original)) as source:
            color = source.getpixel((0, 0))
        data = base64.b64decode(image["imageBase64"], validate=True)
        assert base64.b64decode(image["hash"], validate=True) == hashlib.sha256(data).digest()
        with Image.open(BytesIO(data)) as decoded:
            assert decoded.getpixel((600, 750)) == pytest.approx(color, abs=3)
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
    feed = app.get_feed()
    assert len(feed) == 3
    assert {post["id"]: post for post in feed} == {post["id"]: post for post in created}
    keys = [(post["createdAt"], post["id"]) for post in feed]
    assert keys == sorted(keys, reverse=True)


@pytest.mark.parametrize("visibility", [1, 2])
def test_own_posts_are_visible_at_each_visibility(app, photo_bytes, visibility):
    app.create_profile(postVisibility=visibility)
    created = app.create_post("My post", photo_bytes)
    assert created["postVisibility"] == visibility
    assert app.get_feed() == [created]


def test_feed_requires_profile(app):
    assert app.expect(app.request("GET", "/feed"), 409)["error"]["code"] == "profile_required"


def test_post_requires_profile_and_rejection_does_not_create_a_post(app, photo_bytes):
    response = app.request("POST", "/posts", json={
        "description": "Should not be saved",
        "imagesBase64": [base64.b64encode(photo_bytes).decode("ascii")],
        "imageCrops": [center_crop(photo_bytes, POST_FRAME)],
    })
    assert app.expect(response, 409)["error"]["code"] == "profile_required"
    app.create_profile()
    assert app.get_feed() == []


@pytest.mark.parametrize("count", [0, 6], ids=["no-pictures", "six-pictures"])
def test_invalid_picture_count_preserves_existing_content(app, photo_bytes, count):
    app.create_profile()
    original = app.create_post("Keep me", photo_bytes)
    storage = app.storage()
    inventory = app.inventory()
    response = app.request("POST", "/posts", json={
        "description": "Rejected",
        "imagesBase64": [base64.b64encode(photo_bytes).decode("ascii")] * count,
        "imageCrops": [center_crop(photo_bytes, POST_FRAME)] * count,
    })
    assert app.expect(response, 400)["error"]["code"] == "invalid_json"
    assert app.get_feed() == [original]
    assert app.storage() == storage
    assert app.inventory() == inventory


@pytest.mark.parametrize("change", ["reorder", "six-pictures", "missing-bytes", "corrupt-bytes", "hash-mismatch"])
def test_invalid_picture_bundle_is_rejected_without_partial_post(peer_apps, gallery, change):
    import copy
    from test_deletions import connected, separate

    alice, bob, relay = connected(peer_apps)
    separate(alice, bob, relay)
    post = alice.create_post("Ordered gallery", gallery)
    valid = alice.export_bundle(bob.get_profile()["id"])
    invalid = copy.deepcopy(valid)
    images = invalid["posts"][0]["images"]
    if change == "reorder":
        images.reverse()
    elif change == "six-pictures":
        images.append(images[0])
    elif change == "hash-mismatch":
        # Substitute another valid JPEG without changing the signed hash.
        invalid["images"][-1]["data"] = invalid["images"][0]["data"]
    elif change == "missing-bytes":
        invalid["images"].pop()
    else:
        invalid["images"][-1]["data"] = base64.b64encode(b"corrupt").decode("ascii")
    bob.import_bundle(invalid)
    assert bob.get_feed() == []
    assert bob.storage()["posts"] == []
    assert all(not bob.image_exists(image["hash"]) for image in post["images"])
    bob.import_bundle(valid)
    assert bob.get_feed() == [post]
