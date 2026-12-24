import pytest


def test_fresh_instance_is_ready(app, fresh_launch):
    health = app.health()
    assert health["apiVersion"] == 1
    assert health["ready"] is True
    assert health["profileState"] == "needsProfile"
    assert health["peerTransport"] == "disabled"
    assert health["runID"]
    error = app.expect(app.request("GET", "/profile"), 409)
    assert error["error"]["code"] == "profile_required"


def test_create_and_retrieve_profile(app):
    created = app.create_profile(username="alice", name="Alice", bio="Hello 🌍", postVisibility=2)
    assert isinstance(created["id"], str) and created["id"]
    assert created["username"] == "alice"
    assert created["name"] == "Alice"
    assert created["bio"] == "Hello 🌍"
    assert created["postVisibility"] == 2
    assert app.get_profile() == created
    assert app.health()["profileState"] == "ready"


def test_profile_defaults(app):
    created = app.create_profile()
    assert created["bio"] == ""
    assert created["postVisibility"] == 1
    assert app.get_profile() == created


def test_profile_whitespace_is_trimmed(app):
    app.create_profile(username="  alice\n", name="\tAlice  ", bio="  Hello\n")
    profile = app.get_profile()
    assert profile["username"] == "alice"
    assert profile["name"] == "Alice"
    assert profile["bio"] == "Hello"


@pytest.mark.parametrize("visibility", [1, 2])
def test_supported_profile_visibility(app, visibility):
    app.create_profile(postVisibility=visibility)
    assert app.get_profile()["postVisibility"] == visibility


def test_duplicate_profile_is_rejected_without_replacing_original(app):
    original = app.create_profile()
    response = app.request("POST", "/profile", json={"username": "bob", "name": "Bob"})
    assert app.expect(response, 409)["error"]["code"] == "profile_exists"
    assert app.get_profile() == original
