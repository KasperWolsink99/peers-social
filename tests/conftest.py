from __future__ import annotations

from contextlib import ExitStack, contextmanager
from pathlib import Path
import socket
import time

import pytest
import requests

from support.client import AppClient
from support.launchers.ios import IOSLauncher
from support.launchers.android import AndroidLauncher
from support.relay import PeerRelay


def pytest_addoption(parser):
    group = parser.getgroup("peers")
    group.addoption("--platform", choices=["ios", "android"], default="ios")
    group.addoption("--android-device", help="Online adb serial (default: sole online device)")
    group.addoption("--ios-device", default="booted", help="Booted simulator UDID (default: sole booted simulator)")
    group.addoption("--ios-peer-device", help="Second booted simulator with the Debug app installed; enables sync scenarios")
    group.addoption("--ios-third-device", help="Third booted simulator for onward-propagation scenarios")
    group.addoption("--skip-onward-propagation", action="store_true",
                    help="Explicitly skip scenarios requiring three simulators")
    group.addoption("--bundle-id", default="nl.kasperwolsink.peers")
    group.addoption("--startup-timeout", type=float, default=30, help="Seconds to wait for HTTP readiness")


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
    # OS chooses a free host port. Release immediately before launch. A conflicting
    # listener is detected through readiness/contract checks; no fixed port shared
    # between tests or developers is assumed.
    with socket.socket() as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]
    client = AppClient(f"http://127.0.0.1:{port}")
    tmp_path.mkdir(parents=True, exist_ok=True)
    try:
        launcher.start(port, tmp_path, transport_environment=transport_environment)
        wait_for_ready(client, timeout, tmp_path, seen_runs,
                       transport="socket" if transport_environment else "disabled")
        yield client
    finally:
        client.close()
        launcher.stop()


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
    directory = getattr(item, "peers_log_directory", None)
    if report.failed and directory is not None:
        report.sections.append(("App logs", f"Directory: {directory}\n{log_tail(directory)}"))


@pytest.fixture
def photo_bytes():
    return (Path(__file__).parent / "fixtures" / "photo.png").read_bytes()


@pytest.fixture
def app(launcher, pytestconfig, tmp_path, request, seen_runs):
    request.node.peers_log_directory = tmp_path
    with running_app(launcher, pytestconfig, tmp_path, seen_runs) as client:
        yield client


@pytest.fixture
def sync_timing(request):
    """Override real scheduler intervals per scenario through indirect parametrization."""
    return getattr(request, "param", {})


@pytest.fixture
def peer_apps(pytestconfig, tmp_path, request, seen_runs, sync_timing):
    if pytestconfig.getoption("--platform") != "ios":
        raise pytest.UsageError("Android multi-device test support is not implemented; select local scenarios with scripts/test-android.sh")
    second_device = pytestconfig.getoption("--ios-peer-device")
    if not second_device:
        raise pytest.UsageError("Pass --ios-device and --ios-peer-device for two-app sync scenarios")
    if hasattr(pytestconfig, "workerinput"):
        raise pytest.UsageError("Run simulator scenarios serially")
    first_device = pytestconfig.getoption("--ios-device")
    if first_device == "booted" or first_device == second_device:
        raise pytest.UsageError("Select two distinct booted simulator UDIDs")
    bundle_id = pytestconfig.getoption("--bundle-id")
    launchers = [IOSLauncher(device, bundle_id) for device in (first_device, second_device)]
    request.node.peers_log_directory = tmp_path
    with ExitStack() as stack:
        relay = stack.enter_context(PeerRelay())
        clients = [stack.enter_context(running_app(
            launcher, pytestconfig, tmp_path / endpoint, seen_runs, {**relay.environment(endpoint), **{
                "PEERS_TEST_SYNC_" + key.upper(): str(value) for key, value in sync_timing.items()
            }}
        )) for launcher, endpoint in zip(launchers, ("alice", "bob"))]
        yield clients[0], clients[1], relay


@pytest.fixture
def three_peer_apps(pytestconfig, tmp_path, request, seen_runs, sync_timing):
    if pytestconfig.getoption("--platform") != "ios":
        raise pytest.UsageError("Android multi-device test support is not implemented; select local scenarios with scripts/test-android.sh")
    if pytestconfig.getoption("--skip-onward-propagation"):
        pytest.skip("Onward-propagation scenarios explicitly disabled")
    devices = [pytestconfig.getoption(name) for name in
               ("--ios-device", "--ios-peer-device", "--ios-third-device")]
    if not all(devices):
        raise pytest.UsageError("Pass three simulator UDIDs or explicitly use --skip-onward-propagation")
    if "booted" in devices or len(set(devices)) != 3:
        raise pytest.UsageError("Select three distinct booted simulator UDIDs")
    if hasattr(pytestconfig, "workerinput"):
        raise pytest.UsageError("Run simulator scenarios serially")
    request.node.peers_log_directory = tmp_path
    with ExitStack() as stack:
        relay = stack.enter_context(PeerRelay())
        clients = [stack.enter_context(running_app(
            IOSLauncher(device, pytestconfig.getoption("--bundle-id")), pytestconfig,
            tmp_path / endpoint, seen_runs, {**relay.environment(endpoint), **{
                "PEERS_TEST_SYNC_" + key.upper(): str(value) for key, value in sync_timing.items()
            }}
        )) for device, endpoint in zip(devices, ("alice", "bob", "charlie"))]
        yield *clients, relay


@pytest.fixture
def restart_app(request, pytestconfig, tmp_path, seen_runs):
    """Optional launcher capability; HTTP assertions remain platform-independent."""
    if pytestconfig.getoption("--platform") != "android":
        pytest.skip("The iOS launcher does not yet support preserving a namespace across restart")
    launcher = request.getfixturevalue("launcher")
    client = request.getfixturevalue("app")

    def restart():
        launcher.restart()
        return wait_for_ready(client, pytestconfig.getoption("--startup-timeout"),
                              tmp_path, seen_runs, profile_state="ready")
    return restart
