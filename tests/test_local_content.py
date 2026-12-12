"""Local interaction behavior shared by the Android and iOS application layers."""
import base64
import hashlib
import time
import uuid

import pytest


def test_comment_is_trimmed_signed_and_attributed_to_current_profile(app, photo_bytes):
    profile = app.create_profile()
    post = app.create_post("Discuss this", photo_bytes)
    started = time.time() * 1000
    comment = app.add_comment(post["id"], " \u0085 Hello 🌍\n ")
    assert comment["body"] == "Hello 🌍"
    assert comment["postId"] == post["id"]
    assert comment["authorId"] == profile["id"]
    assert type(comment["createdAt"]) is int
    assert started - 5000 <= comment["createdAt"] <= time.time() * 1000 + 5000
    assert len(base64.b64decode(comment["signature"], validate=True)) == 64
    assert app.storage()["comments"] == [comment]
    stored_post = app.storage()["posts"][0]
    assert base64.b64decode(stored_post["images"][0]["hash"], validate=True) == hashlib.sha256(
        base64.b64decode(post["images"][0]["imageBase64"], validate=True)
    ).digest()
    assert len(base64.b64decode(stored_post["signature"], validate=True)) == 64


def test_like_toggle_retains_one_record_with_increasing_sequence(app, photo_bytes):
    profile = app.create_profile()
    post = app.create_post("Like this", photo_bytes)
    for sequence, liked in enumerate((True, False, True), start=1):
        response = app.request("POST", "/likes/toggle", json={"id": post["id"]})
        assert app.expect(response, 200) == {"liked": liked}
        likes = app.storage()["likes"]
        assert len(likes) == 1
        assert likes[0]["postId"] == post["id"]
        assert likes[0]["profileId"] == profile["id"]
        assert likes[0]["isLiked"] is liked
        assert likes[0]["sequence"] == sequence
        assert len(base64.b64decode(likes[0]["signature"], validate=True)) == 64
    assert app.get_feed() == [post]


@pytest.mark.parametrize("body", ["", " \n\t\u0085\u2003 "], ids=["empty", "unicode-whitespace"])
def test_empty_comment_rejection_preserves_existing_content(app, photo_bytes, body):
    app.create_profile()
    post = app.create_post("Keep this", photo_bytes)
    app.add_comment(post["id"], "Keep this comment")
    before = app.storage()
    response = app.request("POST", "/comments", json={"postId": post["id"], "body": body})
    assert app.expect(response, 400)["error"]["code"] == "invalid_comment"
    assert app.storage() == before
    assert app.get_feed() == [post]
    assert app.add_comment(post["id"], "Still usable")["body"] == "Still usable"


@pytest.mark.parametrize("path, fields", [
    ("/posts/delete", {}),
    ("/comments/delete", {}),
    ("/likes/toggle", {}),
    ("/comments", {"body": "No post"}),
])
def test_missing_content_rejection_preserves_storage(app, photo_bytes, path, fields):
    app.create_profile()
    app.create_post("Keep me", photo_bytes)
    before = app.storage()
    key = "postId" if path == "/comments" else "id"
    response = app.request("POST", path, json={key: str(uuid.uuid4()), **fields})
    assert app.expect(response, 404)["error"]["code"] == "not_found"
    assert app.storage() == before


@pytest.mark.parametrize("method, path", [
    ("POST", "/comments"), ("POST", "/comments/delete"),
    ("POST", "/likes/toggle"), ("POST", "/posts/delete"),
    ("GET", "/test/storage"), ("POST", "/test/images"),
])
def test_interactions_and_diagnostics_require_profile(app, method, path):
    response = app.request(method, path, json={})
    assert app.expect(response, 409)["error"]["code"] == "profile_required"
    app.create_profile()
    assert app.storage() == {"posts": [], "comments": [], "likes": [], "deletions": [],
                             "validDeletionSignatures": True}
