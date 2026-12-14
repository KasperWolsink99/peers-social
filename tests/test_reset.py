"""Reset is a local Debug operation. Socket peers keep their own lifecycle."""

import base64
from contextlib import contextmanager
from types import SimpleNamespace
from unittest.mock import Mock

import pytest
import requests

import conftest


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


@pytest.mark.parametrize("failure", ["timeout", "wrong-run", "dirty", "failed-case"])
def test_single_process_reuses_then_recovers(monkeypatch, failure):
    events = []
    health = {"apiVersion": 1, "ready": True, "peerTransport": "disabled",
              "profileState": "needsProfile", "runID": "first"}

    @contextmanager
    def launch(launcher, config, directory, seen_runs):
        events.append(("start", directory))
        try:
            yield SimpleNamespace(run_id=directory, reset=Mock(return_value=health))
        finally:
            events.append(("stop", directory))

    monkeypatch.setattr(conftest, "running_app", launch)
    process = conftest.SingleProcess()
    first = process.acquire(None, None, "first", set())
    assert process.acquire(None, None, "second", set()) is first
    first.reset.assert_called_once_with()
    if failure == "timeout":
        first.reset.side_effect = requests.Timeout()
    elif failure == "wrong-run":
        first.reset.return_value = dict(health, runID="unexpected")
    elif failure == "dirty":
        first.reset.return_value = dict(health, profileState="ready")
    else:
        process.failed = True
    assert process.acquire(None, None, "third", set()) is not first
    process.stop()
    assert events == [("start", "first"), ("stop", "first"), ("start", "third"), ("stop", "third")]
