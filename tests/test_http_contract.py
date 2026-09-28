import pytest


@pytest.mark.parametrize("body", [
    '{',
    '[]',
    '{"username":"alice"}',
    '{"username":7,"name":"Alice"}',
    '{"username":"alice","name":"Alice","postVisibility":4}',
    '{"username":"alice","name":"Alice","imageBase64":"not base64!"}',
], ids=["malformed", "wrong-shape", "missing-name", "wrong-type", "visibility", "image"])
def test_invalid_profile_request_leaves_instance_unconfigured(app, body):
    response = app.request("POST", "/profile", data=body, headers={"Content-Type": "application/json"})
    error = app.expect(response, 400)["error"]
    assert error["code"] == "invalid_json"
    assert error["message"]
    assert app.health()["profileState"] == "needsProfile"
    assert app.expect(app.request("GET", "/profile"), 409)["error"]["code"] == "profile_required"
    # The same instance remains usable after the rejected input.
    created = app.create_profile()
    assert app.get_profile() == created


@pytest.mark.parametrize("payload", [
    {"description": "Missing image"},
    {"description": "Bad image", "imageBase64": "not base64!"},
    {"description": 7, "imageBase64": "aGVsbG8="},
])
def test_invalid_post_does_not_change_existing_feed(app, photo_bytes, payload):
    profile = app.create_profile()
    original = app.create_post("Keep me", photo_bytes)
    response = app.request("POST", "/posts", json=payload)
    assert app.expect(response, 400)["error"]["code"] == "invalid_json"
    assert app.get_profile() == profile
    assert app.get_feed() == [original]


def test_post_requires_json_content_type(app):
    response = app.request("POST", "/profile", data='{"username":"alice","name":"Alice"}',
                           headers={"Content-Type": "text/plain"})
    assert app.expect(response, 415)["error"]["code"] == "json_required"
    assert app.health()["profileState"] == "needsProfile"


def test_unknown_endpoint_returns_json_error(app):
    response = app.request("GET", "/does-not-exist")
    error = app.expect(response, 404)["error"]
    assert error["code"] == "not_found"
    assert error["message"]


def test_unsupported_method_leaves_profile_unchanged(app):
    original = app.create_profile()
    response = app.request("DELETE", "/profile")
    assert app.expect(response, 405)["error"]["code"] == "method_not_allowed"
    assert {method.strip() for method in response.headers["Allow"].split(",")} == {"GET", "POST"}
    assert app.get_profile() == original
