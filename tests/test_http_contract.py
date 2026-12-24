import pytest


@pytest.mark.parametrize("body", [
    '{',
    '[]',
    '{"username":"alice"}',
    '{"username":7,"name":"Alice"}',
    '{"username":"alice","name":"Alice","postVisibility":3}',
    '{"username":"alice","name":"Alice","postVisibility":4}',
    '{"username":"alice","name":"Alice","imageBase64":"not base64!"}',
], ids=["malformed", "wrong-shape", "missing-name", "wrong-type", "removed-visibility", "visibility-out-of-range", "image"])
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


VALID_CROP = {"left": 0.0, "top": 0.0, "width": 0.8, "height": 1.0}


@pytest.mark.parametrize("payload", [
    {"description": "Missing image"},
    {"description": "Bad image", "imagesBase64": ["not base64!"], "imageCrops": [VALID_CROP]},
    {"description": 7, "imagesBase64": ["aGVsbG8="], "imageCrops": [VALID_CROP]},
    {"description": "Wrong shape", "imagesBase64": "aGVsbG8="},
    {"description": "Invalid entry", "imagesBase64": [None]},
    {"description": "Invalid second image", "imagesBase64": ["aGVsbG8=", "not base64!"],
     "imageCrops": [VALID_CROP, VALID_CROP]},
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


@pytest.mark.parametrize("method,path", [
    ("GET", "/peers"),
    ("POST", "/peers/connect"),
    ("POST", "/peers/respond"),
    ("POST", "/sync"),
    ("GET", "/test/sync/inventory"),
    ("POST", "/test/sync/export"),
    ("POST", "/test/sync/import"),
])
def test_peer_and_bundle_operations_require_profile(app, method, path):
    response = app.request(method, path, **({"json": {}} if method == "POST" else {}))
    assert app.expect(response, 409)["error"]["code"] == "profile_required"
    assert app.health()["profileState"] == "needsProfile"


@pytest.mark.parametrize("path,payload", [
    ("/peers/connect", {"endpointId": 7}),
    ("/peers/respond", {"endpointId": "missing", "accept": "true"}),
    ("/test/sync/export", {"recipientId": "missing", "inventory": {}}),
    ("/test/sync/import", {}),
])
def test_invalid_peer_and_bundle_requests_preserve_content(app, photo_bytes, path, payload):
    app.create_profile()
    original = app.create_post("Keep me", photo_bytes)
    storage = app.storage()
    inventory = app.inventory()
    response = app.request("POST", path, json=payload)
    assert app.expect(response, 400)["error"]["code"] == "invalid_json"
    assert app.get_feed() == [original]
    assert app.storage() == storage
    assert app.inventory() == inventory
    assert app.peers()["peers"] == []


def test_unavailable_peer_actions_and_empty_manual_sync(app):
    app.create_profile()
    response = app.request("POST", "/peers/connect", json={"endpointId": "missing"})
    assert app.expect(response, 404)["error"]["code"] == "peer_not_found"
    response = app.request("POST", "/peers/respond", json={"endpointId": "missing", "accept": True})
    assert app.expect(response, 409)["error"]["code"] == "request_not_found"
    app.sync()
    assert app.peers()["peers"] == []
    assert app.sync_events() == []


def test_sync_event_diagnostics_are_available_before_profile(app):
    assert app.sync_events() == []
