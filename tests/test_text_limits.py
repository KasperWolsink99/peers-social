"""Both apps count Unicode scalars after trimming Unicode White_Space."""
import base64
import json
from pathlib import Path

import pytest

from support.client import POST_FRAME, center_crop


PADDING = "\t\u0085\u00a0\u2003\u202f\u3000\n"


def boundary(limit):
    # One supplementary scalar plus a decomposed two-scalar grapheme.
    return "🌍" * (limit - 2) + "e\u0301"


def test_exact_limits_accept_trimmed_unicode_and_preserve_scalars(app, photo_bytes):
    fields = {"username": boundary(30), "name": boundary(50), "bio": boundary(150)}
    app.create_profile(**{key: PADDING + value + PADDING for key, value in fields.items()})
    profile = app.get_profile()
    assert {key: profile[key] for key in fields} == fields
    post = app.create_post(PADDING + boundary(1000) + PADDING, photo_bytes)
    assert post["description"] == boundary(1000)
    comment = app.add_comment(post["id"], PADDING + boundary(500) + PADDING)
    assert comment["body"] == boundary(500)
    assert app.storage()["comments"] == [comment]


@pytest.mark.parametrize(("field", "value"), [
    ("username", boundary(30) + "x"),
    ("name", boundary(50) + "x"),
    ("bio", boundary(150) + "x"),
    ("username", PADDING),
    ("name", PADDING),
], ids=["long-username", "long-name", "long-bio", "blank-username", "blank-name"])
def test_invalid_profile_text_allows_retry(app, field, value):
    fields = {"username": "alice", "name": "Alice", field: value}
    response = app.request("POST", "/profile", json=fields)
    assert app.expect(response, 400)["error"]["code"] == "invalid_profile"
    assert app.health()["profileState"] == "needsProfile"
    assert app.create_profile(bio=PADDING)["bio"] == ""


def test_overlong_post_and_comment_preserve_existing_content(app, photo_bytes):
    app.create_profile()
    post = app.create_post(PADDING, photo_bytes)
    assert post["description"] == ""
    app.add_comment(post["id"], "Keep me")
    before = app.storage()
    response = app.request("POST", "/posts", json={
        "description": boundary(1000) + "x",
        "imagesBase64": [base64.b64encode(photo_bytes).decode("ascii")],
        "imageCrops": [center_crop(photo_bytes, POST_FRAME)],
    })
    assert app.expect(response, 400)["error"]["code"] == "invalid_description"
    response = app.request("POST", "/comments", json={
        "postId": post["id"], "body": boundary(500) + "x",
    })
    assert app.expect(response, 400)["error"]["code"] == "invalid_comment"
    assert app.storage() == before
    assert app.get_feed() == [post]


def test_correctly_signed_oversized_profiles_cannot_replace_valid_revision(app):
    app.create_profile()
    # Ed25519 test vectors use the all-zero 32-byte seed and peers:profile:v2.
    # Revision 1 is at all three limits. Later revisions exceed one field each.
    fixture = Path(__file__).parent / "fixtures" / "text_limit_profiles.json"
    profiles = json.loads(fixture.read_text())
    bundle = {key: [] for key in ("posts", "images", "profilePhotos", "likes", "comments", "deletions")}
    app.import_bundle({**bundle, "profiles": profiles})
    assert app.inventory()["profiles"][profiles[0]["id"]] == 1
