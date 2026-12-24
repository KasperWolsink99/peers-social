from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor, wait
from contextlib import ExitStack, contextmanager
from contextvars import copy_context
from enum import IntEnum
from functools import partial
from threading import Lock
from io import BytesIO
from pathlib import Path
import base64
import logging
import math
import socket
import time

import pytest
import requests
from PIL import Image

from support import deadline
from support.client import AppClient
from support.launchers.ios import IOSLauncher
from support.launchers.android import AndroidLauncher
from support.relay import PeerRelay


def pytest_addoption(parser):
    group = parser.getgroup("peers")
    group.addoption("--single-device", action="store_true",
                    help="Run only single-device application scenarios, including restarts")
    group.addoption("--two-device", action="store_true", help="Run only two-device scenarios")
    group.addoption("--three-device", action="store_true", help="Run only three-device scenarios")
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
    group.addoption("--test-timeout", type=float, default=90,
                    help="Total seconds per test including setup and teardown (default: 90)")
    group.addoption("--startup-timeout", type=float, default=30, help="Seconds to wait for HTTP readiness")
    group.addoption("--request-timeout", type=float, default=30, help="Seconds to wait for each application HTTP request")


def pytest_configure(config):
    seconds = config.getoption("--test-timeout")
    if not math.isfinite(seconds) or seconds <= 0:
        raise pytest.UsageError("--test-timeout must be finite and positive")


_budget = pytest.StashKey[deadline.Budget]()


@pytest.hookimpl(wrapper=True, tryfirst=True)
def pytest_runtest_setup(item):
    item.stash[_budget] = deadline.Budget(item.config.getoption("--test-timeout"))
    with item.stash[_budget].phase("setup"):
        return (yield)


@pytest.hookimpl(wrapper=True, tryfirst=True)
def pytest_runtest_call(item):
    with item.stash[_budget].phase("call"):
        return (yield)


@pytest.hookimpl(wrapper=True, tryfirst=True)
def pytest_runtest_teardown(item):
    with item.stash[_budget].phase("teardown"):
        return (yield)


class DeviceGroup(IntEnum):
    NO_DEVICE = 0
    REUSABLE = 1
    FRESH = 2
    PAIR = 3
    TRIPLE = 4


def device_group(item):
    # fixturenames includes indirect dependencies. A peer fixture takes priority
    # even if a helper also requests a single-device fixture.
    fixtures = item.fixturenames
    if "three_peer_apps" in fixtures:
        return DeviceGroup.TRIPLE
    if "peer_apps" in fixtures:
        return DeviceGroup.PAIR
    if "app" not in fixtures:
        return DeviceGroup.NO_DEVICE
    if "restart_app" in fixtures or "fresh_launch" in fixtures:
        return DeviceGroup.FRESH
    return DeviceGroup.REUSABLE


def pytest_collection_modifyitems(config, items):
    modes = {
        "--single-device": (DeviceGroup.REUSABLE, DeviceGroup.FRESH),
        "--two-device": (DeviceGroup.PAIR,),
        "--three-device": (DeviceGroup.TRIPLE,),
    }
    selected = [flag for flag in modes if config.getoption(flag)]
    if len(selected) > 1:
        raise pytest.UsageError(f"{selected[0]} conflicts with {selected[1]}")
    mode = selected[0] if selected else None
    if config.getoption("--interoperability"):
        if mode and mode != "--two-device":
            raise pytest.UsageError(f"{mode} conflicts with --interoperability")
        mode = "--two-device"
    if mode == "--three-device" and config.getoption("--skip-onward-propagation"):
        raise pytest.UsageError("--three-device conflicts with --skip-onward-propagation")
    groups = {group: [] for group in DeviceGroup}
    deselected = []
    for item in items:
        group = device_group(item)
        if mode and group not in modes[mode]:
            deselected.append(item)
        else:
            groups[group].append(item)
    items[:] = [item for group in groups.values() for item in group]
    if deselected:
        config.hook.pytest_deselected(items=deselected)


_timings = pytest.StashKey[dict[str, float]]()


@pytest.hookimpl(wrapper=True)
def pytest_runtest_protocol(item):
    result = yield
    reporter = item.config.pluginmanager.getplugin("terminalreporter")
    phases = item.stash.get(_timings, {})
    if reporter and item.config.getoption("verbose") > 0 and phases:
        if device_group(item) == DeviceGroup.NO_DEVICE:
            platform = "infrastructure"
        elif item.config.getoption("--interoperability"):
            platform = "mixed"
        else:
            platform = item.config.getoption("--platform")
        parts = ", ".join(f"{name} {duration:.2f}s" for name, duration in phases.items())
        reporter.write_line(f"  [{platform}] {item.name}  {sum(phases.values()):.2f}s ({parts})")
    return result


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


def available_ports(count):
    # Keep all reservations bound until every peer has a distinct host port.
    with ExitStack() as stack:
        ports = []
        for _ in range(count):
            reservation = stack.enter_context(socket.socket())
            reservation.bind(("127.0.0.1", 0))
            ports.append(reservation.getsockname()[1])
        return ports


@contextmanager
def running_app(launcher, pytestconfig, tmp_path, seen_runs, transport_environment=None, *, port=None):
    timeout = pytestconfig.getoption("--startup-timeout")
    if timeout <= 0:
        raise pytest.UsageError("--startup-timeout must be positive")
    request_timeout = pytestconfig.getoption("--request-timeout")
    if not math.isfinite(request_timeout) or request_timeout <= 0:
        raise pytest.UsageError("--request-timeout must be finite and positive")
    if port is None:
        port, = available_ports(1)
    client = AppClient(f"http://127.0.0.1:{port}", timeout=request_timeout)
    tmp_path.mkdir(parents=True, exist_ok=True)
    try:
        launcher.start(port, tmp_path, transport_environment=transport_environment)
        wait_for_ready(client, timeout, tmp_path, seen_runs,
                       transport="socket" if transport_environment else "disabled")
        yield client
    finally:
        try:
            client.close()
        finally:
            launcher.stop()


_seen_runs_lock = Lock()


def wait_for_ready(client, timeout, tmp_path, seen_runs, *, transport="disabled", profile_state="needsProfile"):
    end = deadline.end_after(timeout)
    last_status = "No response"
    while (remaining := end - time.monotonic()) > 0:
        try:
            response = client.request("GET", "/health", timeout=min(1, remaining))
            last_status = f"HTTP {response.status_code}: {response.text[:1000]}"
            if response.status_code == 200:
                health = client.expect(response, 200)
                if health.get("ready") is True:
                    assert health.get("apiVersion") == 1, health
                    assert health.get("peerTransport") == transport, health
                    assert health.get("profileState") == profile_state, health
                    run_id = health.get("runID")
                    assert isinstance(run_id, str) and run_id, health
                    with _seen_runs_lock:
                        assert run_id not in seen_runs, "App reused a prior process run ID"
                        seen_runs.add(run_id)
                    client.run_id = run_id
                    return health
            elif response.status_code != 503:
                pytest.fail(f"Unexpected readiness response: {last_status}")
        except requests.ConnectionError as error:
            last_status = str(error)
        except requests.Timeout as error:
            last_status = str(error)
        time.sleep(min(0.1, max(0, end - time.monotonic())))
    deadline.check()
    pytest.fail(f"App did not become ready in {timeout}s. {last_status}\n{log_tail(tmp_path)}")


@pytest.hookimpl(hookwrapper=True)
def pytest_runtest_makereport(item, call):
    outcome = yield
    report = outcome.get_result()
    item.stash.setdefault(_timings, {})[report.when] = report.duration
    if report.failed and hasattr(item, "reused_process"):
        item.reused_process.failed = True
    directory = getattr(item, "peers_log_directory", None)
    if report.failed and directory is not None:
        report.sections.append(("App logs", f"Directory: {directory}\n{log_tail(directory)}"))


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


class SingleProcess:
    """Own the launcher and its logs until a scenario needs a new process."""

    def __init__(self):
        self.stack = ExitStack()
        self.client = None
        self.failed = False

    def stop(self):
        self.client = None
        self.failed = False
        self.stack.close()

    def acquire(self, launcher, config, directory, seen_runs):
        if self.failed:
            self.stop()
        if self.client is not None:
            try:
                health = self.client.reset()
                assert health == {
                    "apiVersion": 1, "ready": True, "peerTransport": "disabled",
                    "profileState": "needsProfile", "runID": self.client.run_id,
                }, health
            except (requests.RequestException, AssertionError, ValueError) as error:
                logging.warning("Reset failed in %s, launching a fresh app: %s", self.directory, error)
                self.stop()
                deadline.check()
        if self.client is None:
            self.directory = directory
            self.client = self.stack.enter_context(running_app(launcher, config, directory, seen_runs))
        return self.client


@pytest.fixture(scope="session")
def single_process():
    process = SingleProcess()
    try:
        yield process
    finally:
        process.stop()


@pytest.fixture
def fresh_launch():
    """Request an isolated process for a startup scenario."""


@pytest.fixture
def app(launcher, pytestconfig, tmp_path, request, seen_runs, single_process):
    request.node.peers_log_directory = tmp_path
    if device_group(request.node) == DeviceGroup.FRESH:
        single_process.stop()
        with running_app(launcher, pytestconfig, tmp_path, seen_runs) as client:
            yield client
        return

    control = single_process.acquire(launcher, pytestconfig, tmp_path, seen_runs)
    request.node.reused_process = single_process
    request.node.peers_log_directory = single_process.directory
    # Keep cookies, headers and other per-test HTTP settings out of the control session.
    client = AppClient(control.base_url, timeout=control.timeout)
    try:
        yield client
    finally:
        client.close()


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


def run_peer_tasks(tasks):
    # Join the entire phase before surfacing errors, including late successes
    # that must be cleaned up after another peer failed to start.
    with ThreadPoolExecutor(max_workers=len(tasks)) as pool:
        futures = [pool.submit(copy_context().run, task) for task in tasks]
        # If the phase alarm interrupts this wait, executor shutdown still joins
        # the workers before callers can start unwinding their resource stacks.
        wait(futures)
    errors = [error for future in futures if (error := future.exception()) is not None]
    if len(errors) > 1:
        raise BaseExceptionGroup("Multiple peer operations failed", errors)
    return [future.result() for future in futures]


@contextmanager
def running_peers(pytestconfig, tmp_path, request, seen_runs, sync_timing, count):
    launchers = peer_launchers(pytestconfig, count)
    request.node.peers_log_directory = tmp_path
    timing = {"PEERS_TEST_SYNC_" + key.upper(): str(value) for key, value in sync_timing.items()}
    with PeerRelay() as relay:
        ports = available_ports(count)
        stacks = [ExitStack() for _ in launchers]

        def start(index):
            endpoint = ("alice", "bob", "charlie")[index]
            return stacks[index].enter_context(running_app(
                launchers[index], pytestconfig, tmp_path / endpoint, seen_runs,
                {**relay.environment(endpoint), **timing}, port=ports[index],
            ))

        try:
            clients = run_peer_tasks([partial(start, index) for index in range(count)])
            request.node.peer_launchers = dict(zip(clients, launchers, strict=True))
            yield (*clients, relay)
        finally:
            run_peer_tasks([stack.close for stack in stacks])


@pytest.fixture
def peer_apps(pytestconfig, tmp_path, request, seen_runs, sync_timing, single_process):
    single_process.stop()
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
def three_peer_apps(pytestconfig, tmp_path, request, seen_runs, sync_timing, single_process):
    single_process.stop()
    if pytestconfig.getoption("--skip-onward-propagation"):
        pytest.skip("Onward-propagation scenarios explicitly disabled")
    with running_peers(pytestconfig, tmp_path, request, seen_runs, sync_timing, 3) as peers:
        yield peers


@pytest.fixture
def restart_app(app, launcher, pytestconfig, tmp_path, seen_runs):
    """Optional launcher capability; HTTP assertions remain platform-independent."""

    def restart():
        launcher.restart()
        return wait_for_ready(app, pytestconfig.getoption("--startup-timeout"),
                              tmp_path, seen_runs, profile_state="ready")
    return restart
