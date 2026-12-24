from types import SimpleNamespace

import pytest
import conftest


@pytest.mark.parametrize("platform,peer_platform,third_platform,count,expected", [
    ("android", None, None, 2, ["android", "android"]),
    ("android", None, None, 3, ["android", "android", "android"]),
    ("ios", None, None, 3, ["ios", "ios", "ios"]),
    ("android", "ios", "android", 3, ["android", "ios", "android"]),
    ("ios", "android", None, 2, ["ios", "android"]),
], ids=["android-pair", "android-triple", "ios-triple", "mixed-triple", "mixed-pair"])
def test_peer_launchers_select_native_platforms(monkeypatch, platform, peer_platform, third_platform, count, expected):
    monkeypatch.setattr(conftest, "AndroidLauncher", lambda device, bundle: ("android", device, bundle))
    monkeypatch.setattr(conftest, "IOSLauncher", lambda device, bundle: ("ios", device, bundle))
    options = {"--platform": platform, "--peer-platform": peer_platform,
               "--third-platform": third_platform, "--bundle-id": "nl.kasperwolsink.peers"}
    for kind in ("ios", "android"):
        for suffix in ("device", "peer-device", "third-device"):
            options[f"--{kind}-{suffix}"] = f"{kind}-{suffix}"
    launchers = conftest.peer_launchers(SimpleNamespace(getoption=options.get), count)
    assert [item[0] for item in launchers] == expected
    assert [item[1] for item in launchers] == [f"{kind}-{suffix}" for kind, suffix in
                                             zip(expected, ("device", "peer-device", "third-device"))]


@pytest.mark.parametrize("first,second", [(None, "second"), ("same", "same"), ("booted", "second")],
                         ids=["missing", "duplicate", "implicit-simulator"])
def test_peer_launchers_reject_ambiguous_devices(first, second):
    options = {"--platform": "ios", "--ios-device": first, "--ios-peer-device": second}
    with pytest.raises(pytest.UsageError, match="distinct online devices"):
        conftest.peer_launchers(SimpleNamespace(getoption=options.get), 2)


@pytest.mark.parametrize("enabled", [False, True], ids=["full-suite", "interoperability-only"])
def test_interoperability_selection_keeps_only_two_device_scenarios(enabled):
    local = SimpleNamespace(fixturenames=["app"])
    pair = SimpleNamespace(fixturenames=["peer_apps"])
    indirect_pair = SimpleNamespace(fixturenames=["connected", "peer_apps"])
    triple = SimpleNamespace(fixturenames=["three_peer_apps"])
    combined = SimpleNamespace(fixturenames=["peer_apps", "three_peer_apps"])
    unit = SimpleNamespace(fixturenames=["monkeypatch"])
    original = [local, pair, indirect_pair, triple, combined, unit]
    items = original.copy()
    deselections = []
    config = SimpleNamespace(
        getoption=lambda option: enabled,
        hook=SimpleNamespace(pytest_deselected=lambda items: deselections.extend(items)),
    )

    conftest.pytest_collection_modifyitems(config, items)

    assert items == ([pair, indirect_pair] if enabled else original)
    assert deselections == ([local, triple, combined, unit] if enabled else [])
