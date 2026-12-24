"""Reset is a local Debug operation. Socket peers keep their own lifecycle."""

import base64


def test_reset_clears_identity_content_and_feed_state(app, photo_bytes):
    initial = app.health()
    original = app.create_profile(imageBase64=base64.b64encode(photo_bytes).decode())
    post = app.create_post("Before reset", photo_bytes)
    app.toggle_like(post["id"])
    comment = app.add_comment(post["id"], "Remove me")
    app.delete_comment(comment["id"])
    app.feed_window("created")
    app.feed_window("reading")
    app.feed_window("failNextRead")

    assert app.reset() == initial
    assert app.health() == initial
    assert app.expect(app.request("GET", "/profile"), 409)["error"]["code"] == "profile_required"
    assert app.sync_events() == []
    replacement = app.create_profile()
    assert replacement["id"] != original["id"]
    assert original["id"] not in app.inventory()["profilePhotos"]
    assert not app.image_exists(post["images"][0]["hash"])
    assert app.storage() == {"posts": [], "comments": [], "likes": [], "deletions": [],
                             "validDeletionSignatures": True}
    assert app.feed_window() == {"sort": "received", "hasNewPosts": False, "canRetry": False, "posts": []}
    assert app.get_feed() == []
    assert app.reset() == initial
    assert app.reset() == initial


def test_reset_rejects_storage_path_without_mutating(app):
    profile = app.create_profile()
    response = app.request("POST", "/test/reset", json={"directory": "other"})
    assert app.expect(response, 400)["error"]["code"] == "invalid_json"
    assert app.get_profile() == profile


def test_reset_rejects_socket_peers(peer_apps):
    for client in peer_apps[:2]:
        profile = client.create_profile()
        response = client.request("POST", "/test/reset", json={})
        assert client.expect(response, 409)["error"]["code"] == "reset_unavailable"
        assert client.get_profile() == profile
