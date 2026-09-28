from __future__ import annotations

from pathlib import Path
import socket
import time

import pytest
import requests

from support.client import AppClient
from support.launchers.ios import IOSLauncher


def pytest_addoption(parser):
    group = parser.getgroup("peers")
    group.addoption("--platform", choices=["ios"], default="ios")
    group.addoption("--ios-device", default="booted", help="Booted simulator UDID (default: sole booted simulator)")
    group.addoption("--bundle-id", default="nl.kasperwolsink.peers")
    group.addoption("--startup-timeout", type=float, default=30, help="Seconds to wait for HTTP readiness")


@pytest.fixture(scope="session")
def launcher(pytestconfig):
    if hasattr(pytestconfig, "workerinput"):
        raise pytest.UsageError("Run serially: one simulator app cannot serve parallel test instances.")
    return IOSLauncher(pytestconfig.getoption("--ios-device"), pytestconfig.getoption("--bundle-id"))


@pytest.fixture(scope="session")
def seen_runs():
    return set()


def log_tail(directory):
    sections = []
    for path in sorted(directory.glob("*.log")):
        sections.append(f"{path}:\n{path.read_text(errors='replace')[-6000:]}")
    return "\n".join(sections)


@pytest.fixture
def app(launcher, pytestconfig, tmp_path, request, seen_runs):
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
    request.node.peers_log_directory = tmp_path
    try:
        launcher.start(port, tmp_path)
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
                        assert health.get("peerTransport") == "disabled", health
                        assert health.get("profileState") == "needsProfile", health
                        run_id = health.get("runID")
                        assert isinstance(run_id, str) and run_id, health
                        assert run_id not in seen_runs, "App reused a prior test's data namespace"
                        seen_runs.add(run_id)
                        break
                elif response.status_code != 503:
                    pytest.fail(f"Unexpected readiness response: {last_status}")
            except requests.ConnectionError as error:
                last_status = str(error)
            except requests.Timeout as error:
                last_status = str(error)
            time.sleep(min(0.1, max(0, deadline - time.monotonic())))
        else:
            pytest.fail(f"App did not become ready in {timeout}s. {last_status}\n{log_tail(tmp_path)}")
        yield client
    finally:
        client.close()
        launcher.stop()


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
