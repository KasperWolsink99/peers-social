from __future__ import annotations

from contextlib import ExitStack, contextmanager
from io import BytesIO
from pathlib import Path
import base64
import math
import socket
import time

import pytest
import requests
from PIL import Image

from support.client import AppClient
from support.launchers.ios import IOSLauncher
from support.launchers.android import AndroidLauncher
from support.relay import PeerRelay


DEVICE_COUNTS = {"--single-device": 1, "--two-device": 2, "--three-device": 3}


def pytest_addoption(parser):
    group = parser.getgroup("peers")
    for flag, count in DEVICE_COUNTS.items():
        group.addoption(flag, action="store_true", help=f"Run only {count}-device application scenarios")
    group.addoption("--interoperability", action="store_true",
                    help="Select only two-device communication scenarios")
    group.addoption("--platform", choices=["ios", "android"], default="ios")
    group.addoption("--peer-platform", choices=["ios", "android"],
                    help="Second app platform (default: --platform); enables interoperability scenarios")
    group.addoption("--third-platform", choices=["ios", "android"],
                    help="Third app platform (default: --platform)")
    group.addoption("--android-device", help="Online adb serial (default: sole online device)")
    group.addoption("--android-peer-device", help="Second online adb serial for sync scenarios")
    group.addoption("--android-third-device", help="Third online adb serial for onward propagation")
    group.addoption("--ios-device", default="booted", help="Booted simulator UDID (default: sole booted simulator)")
    group.addoption("--ios-peer-device", help="Second booted simulator with the Debug app installed; enables sync scenarios")
    group.addoption("--ios-third-device", help="Third booted simulator for onward-propagation scenarios")
    group.addoption("--skip-onward-propagation", action="store_true",
                    help="Explicitly skip scenarios requiring three simulators")
    group.addoption("--bundle-id", default="nl.kasperwolsink.peers")
    group.addoption("--startup-timeout", type=float, default=30, help="Seconds to wait for HTTP readiness")
    group.addoption("--request-timeout", type=float, default=30, help="Seconds to wait for each application HTTP request")


def required_devices(item):
    # fixturenames includes indirect dependencies. Larger groups take priority.
    if "three_peer_apps" in item.fixturenames:
        return 3
    if "peer_apps" in item.fixturenames:
        return 2
    return 1 if "app" in item.fixturenames else 0


def pytest_collection_modifyitems(config, items):
    flags = [flag for flag in DEVICE_COUNTS if config.getoption(flag)]
    if len(flags) > 1:
        raise pytest.UsageError(f"{flags[0]} conflicts with {flags[1]}")
    count = DEVICE_COUNTS[flags[0]] if flags else None
    if config.getoption("--interoperability"):
        if count not in (None, 2):
            raise pytest.UsageError(f"{flags[0]} conflicts with --interoperability")
        count = 2
    if count == 3 and config.getoption("--skip-onward-propagation"):
        raise pytest.UsageError("--three-device conflicts with --skip-onward-propagation")
    if count is None:
        return
    selected, deselected = [], []
    for item in items:
        target = selected if required_devices(item) == count else deselected
        target.append(item)
    items[:] = selected
    config.hook.pytest_deselected(items=deselected)


@pytest.fixture(scope="session")
def launcher(pytestconfig):
    if hasattr(pytestconfig, "workerinput"):
        raise pytest.UsageError("Run serially: one simulator app cannot serve parallel test instances.")
    if pytestconfig.getoption("--platform") == "android":
        return AndroidLauncher(pytestconfig.getoption("--android-device"), pytestconfig.getoption("--bundle-id"))
    return IOSLauncher(pytestconfig.getoption("--ios-device"), pytestconfig.getoption("--bundle-id"))


@pytest.fixture(scope="session")
def seen_runs():
    return set()


def log_tail(directory):
    sections = []
    for path in sorted(directory.rglob("*.log")):
        sections.append(f"{path}:\n{path.read_text(errors='replace')[-6000:]}")
    return "\n".join(sections)


@contextmanager
def running_app(launcher, pytestconfig, tmp_path, seen_runs, transport_environment=None):
    timeout = pytestconfig.getoption("--startup-timeout")
    if timeout <= 0:
        raise pytest.UsageError("--startup-timeout must be positive")
    request_timeout = pytestconfig.getoption("--request-timeout")
    if not math.isfinite(request_timeout) or request_timeout <= 0:
        raise pytest.UsageError("--request-timeout must be finite and positive")
    # OS chooses a free host port. Release immediately before launch. A conflicting
    # listener is detected through readiness/contract checks; no fixed port shared
    # between tests or developers is assumed.
    with socket.socket() as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]
    client = AppClient(f"http://127.0.0.1:{port}", timeout=request_timeout)
    tmp_path.mkdir(parents=True, exist_ok=True)
    primary_error = None
    try:
        launcher.start(port, tmp_path, transport_environment=transport_environment)
        wait_for_ready(client, timeout, tmp_path, seen_runs,
                       transport="socket" if transport_environment else "disabled")
        yield client
    except BaseException as error:
        primary_error = error
        raise
    finally:
        client.close()
        try:
            launcher.stop()
        except Exception as cleanup_error:
            if primary_error is None:
                raise
            primary_error.add_note(f"Launcher cleanup also failed: {cleanup_error!r}")


def wait_for_ready(client, timeout, tmp_path, seen_runs, *, transport="disabled", profile_state="needsProfile"):
    deadline = time.monotonic() + timeout
    last_status = "No response"
    while time.monotonic() < deadline:
        remaining = deadline - time.monotonic()
        try:
            response = client.request("GET", "/health", timeout=max(0.05, min(1, remaining)))
            last_status = f"HTTP {response.status_code}: {response.text[:1000]}"
            if response.status_code == 200:
                health = client.expect(response, 200)
                if health.get("ready") is True:
                    assert health.get("apiVersion") == 1, health
                    assert health.get("peerTransport") == transport, health
                    assert health.get("profileState") == profile_state, health
                    run_id = health.get("runID")
                    assert isinstance(run_id, str) and run_id, health
                    assert run_id not in seen_runs, "App reused a prior process run ID"
                    seen_runs.add(run_id)
                    return health
            elif response.status_code != 503:
                pytest.fail(f"Unexpected readiness response: {last_status}")
        except requests.ConnectionError as error:
            last_status = str(error)
        except requests.Timeout as error:
            last_status = str(error)
        time.sleep(min(0.1, max(0, deadline - time.monotonic())))
    else:
        pytest.fail(f"App did not become ready in {timeout}s. {last_status}\n{log_tail(tmp_path)}")


@pytest.hookimpl(hookwrapper=True)
def pytest_runtest_makereport(item, call):
    outcome = yield
    report = outcome.get_result()
    if not report.failed:
        return
    directory = getattr(item, "peers_log_directory", None)
    if directory is not None:
        report.sections.append(("App logs", f"Directory: {directory}\n{log_tail(directory)}"))
    # Keep tracebacks in the live log even if the suite is interrupted before its summary.
    terminal = item.config.pluginmanager.getplugin("terminalreporter")
    if terminal is not None:
        terminal.write_line(f"\n{report.nodeid} ({report.when})")
        terminal.write_line(report.longreprtext)


@pytest.fixture
def photo_bytes():
    return (Path(__file__).parent / "fixtures" / "photo.png").read_bytes()


@pytest.fixture
def gallery():
    # Distinct pixels survive re-encoding, unlike trailing bytes appended to a PNG.
    pictures = []
    for level in range(0, 200, 40):
        buffer = BytesIO()
        Image.new("RGB", (8, 10), (level,) * 3).save(buffer, "PNG")
        pictures.append(buffer.getvalue())
    return pictures


@pytest.fixture
def app(launcher, pytestconfig, tmp_path, request, seen_runs):
    request.node.peers_log_directory = tmp_path
    with running_app(launcher, pytestconfig, tmp_path, seen_runs) as client:
        yield client


@pytest.fixture
def sync_timing(request):
    """Override real scheduler intervals per scenario through indirect parametrization."""
    return getattr(request, "param", {})


def peer_launchers(pytestconfig, count):
    if hasattr(pytestconfig, "workerinput"):
        raise pytest.UsageError("Run application scenarios serially")
    platform = pytestconfig.getoption("--platform")
    platforms = [platform, pytestconfig.getoption("--peer-platform") or platform,
                 pytestconfig.getoption("--third-platform") or platform][:count]
    options = [f"--{kind}-{suffix}" for kind, suffix in
               zip(platforms, ("device", "peer-device", "third-device"))]
    devices = [pytestconfig.getoption(option) for option in options]
    if not all(devices) or "booted" in devices or len(set(zip(platforms, devices))) != count:
        raise pytest.UsageError(f"Select {count} distinct online devices with {' '.join(options)}")
    return [(AndroidLauncher if kind == "android" else IOSLauncher)(device, pytestconfig.getoption("--bundle-id"))
            for kind, device in zip(platforms, devices)]


@contextmanager
def running_peers(pytestconfig, tmp_path, request, seen_runs, sync_timing, count):
    launchers = peer_launchers(pytestconfig, count)
    request.node.peers_log_directory = tmp_path
    with ExitStack() as stack:
        relay = stack.enter_context(PeerRelay())
        clients = [stack.enter_context(running_app(
            launcher, pytestconfig, tmp_path / endpoint, seen_runs, {**relay.environment(endpoint), **{
                "PEERS_TEST_SYNC_" + key.upper(): str(value) for key, value in sync_timing.items()
            }}
        )) for launcher, endpoint in zip(launchers, ("alice", "bob", "charlie"))]
        request.node.peer_launchers = dict(zip(clients, launchers, strict=True))
        yield (*clients, relay)


@pytest.fixture
def peer_apps(pytestconfig, tmp_path, request, seen_runs, sync_timing):
    with running_peers(pytestconfig, tmp_path, request, seen_runs, sync_timing, 2) as peers:
        yield peers


@pytest.fixture
def restart_without_image(peer_apps, request, pytestconfig, tmp_path, seen_runs):
    """Simulate loss of a published file inside this scenario's isolated namespace."""
    def restart(client, image_hash):
        digest = base64.b64decode(image_hash, validate=True)
        assert len(digest) == 32
        request.node.peer_launchers[client].restart(missing_image=digest)
        wait_for_ready(client, pytestconfig.getoption("--startup-timeout"), tmp_path, seen_runs,
                       transport="socket", profile_state="ready")
    return restart


@pytest.fixture
def three_peer_apps(pytestconfig, tmp_path, request, seen_runs, sync_timing):
    if pytestconfig.getoption("--skip-onward-propagation"):
        pytest.skip("Onward-propagation scenarios explicitly disabled")
    with running_peers(pytestconfig, tmp_path, request, seen_runs, sync_timing, 3) as peers:
        yield peers


@pytest.fixture
def restart_app(request, pytestconfig, tmp_path, seen_runs):
    """Optional launcher capability; HTTP assertions remain platform-independent."""
    launcher = request.getfixturevalue("launcher")
    client = request.getfixturevalue("app")

    def restart():
        launcher.restart()
        return wait_for_ready(client, pytestconfig.getoption("--startup-timeout"),
                              tmp_path, seen_runs, profile_state="ready")
    return restart
