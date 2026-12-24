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


@pytest.mark.parametrize("mode", [
    "full", "single-device", "two-device", "three-device", "interoperability", "mixed-pair",
])
def test_device_selection_and_stable_order(mode):
    fixtures = {
        "triple": ["three_peer_apps"],
        "restart": ["restart_app", "app"],
        "indirect_pair": ["connected", "peer_apps"],
        "first": ["app"],
        "unit": ["monkeypatch"],
        "startup": ["fresh_launch", "app"],
        "combined": ["peer_apps", "three_peer_apps"],
        "second": ["profile", "app"],
        "pair": ["peer_apps"],
    }
    items = [SimpleNamespace(name=name, fixturenames=deps) for name, deps in fixtures.items()]
    deselected = []
    config = SimpleNamespace(
        getoption=lambda option: option == f"--{mode}" or (
            mode == "mixed-pair" and option in ("--two-device", "--interoperability")
        ),
        hook=SimpleNamespace(pytest_deselected=lambda items: deselected.extend(items)),
    )
    conftest.pytest_collection_modifyitems(config, items)
    single = ["first", "second", "restart", "startup"]
    pairs = ["indirect_pair", "pair"]
    expected = {
        "full": ["unit", *single, *pairs, "triple", "combined"],
        "single-device": single,
        "two-device": pairs,
        "three-device": ["triple", "combined"],
        "interoperability": pairs,
        "mixed-pair": pairs,
    }[mode]
    assert [item.name for item in items] == expected
    assert [item.name for item in deselected] == [name for name in fixtures if name not in expected]


@pytest.mark.parametrize("first,second", [
    ("--single-device", "--two-device"),
    ("--single-device", "--three-device"),
    ("--two-device", "--three-device"),
    ("--single-device", "--interoperability"),
    ("--three-device", "--interoperability"),
    ("--three-device", "--skip-onward-propagation"),
])
def test_conflicting_device_selections(first, second):
    config = SimpleNamespace(getoption=lambda option: option in (first, second))
    with pytest.raises(pytest.UsageError, match="conflicts"):
        conftest.pytest_collection_modifyitems(config, [])
