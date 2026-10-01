"""Profile persistence contract for launchers supporting a preserved-namespace restart."""


def test_profile_survives_process_restart(restart_app, app):
    original = app.create_profile(username="alice", name="Alice", bio="Saved 🌍", postVisibility=3)
    first_run = app.health()["runID"]
    restarted = restart_app()
    assert restarted["runID"] != first_run
    assert restarted["profileState"] == "ready"
    assert app.get_profile() == original
    # The persisted profile still prevents creating a replacement identity.
    response = app.request("POST", "/profile", json={"username": "bob", "name": "Bob"})
    assert app.expect(response, 409)["error"]["code"] == "profile_exists"
    assert app.get_profile() == original
