from contextlib import contextmanager, nullcontext
from contextvars import ContextVar
from threading import Barrier, Event
from types import SimpleNamespace

import pytest

import conftest


@pytest.mark.parametrize("count,failure", [
    (2, None),
    (3, None),
    (3, "startup"),
    (2, "teardown"),
], ids=["pair", "triple", "partial-startup", "failed-teardown"])
def test_peer_lifecycle(monkeypatch, tmp_path, count, failure):
    endpoints = ("alice", "bob", "charlie")[:count]
    starting = Barrier(count, timeout=5)
    stopping = Barrier(count - (failure == "startup"), timeout=5)
    failed_peer_stopped = Event()
    deadline = ContextVar("deadline")
    relay = SimpleNamespace(environment=lambda endpoint: {"endpoint": endpoint}, open=False)

    @contextmanager
    def open_relay():
        relay.open = True
        try:
            yield relay
        finally:
            relay.open = False

    class Launcher:
        def __init__(self, endpoint):
            self.endpoint = endpoint
            self.stops = 0

        def start(self, port, directory, *, transport_environment):
            self.port = port
            assert directory == tmp_path / self.endpoint
            assert transport_environment == {"endpoint": self.endpoint, "PEERS_TEST_SYNC_DEBOUNCE": "42"}
            assert relay.open and deadline.get() == "setup"
            starting.wait()
            if failure == "startup":
                if self.endpoint == "alice":
                    raise RuntimeError("startup failed")
                # The other apps become ready only after the failed one unwinds.
                assert failed_peer_stopped.wait(5)

        def stop(self):
            self.stops += 1
            assert relay.open
            assert deadline.get() == ("setup" if failure == "startup" else "cleanup")
            if failure == "startup" and self.endpoint == "alice":
                failed_peer_stopped.set()
                return
            stopping.wait()
            if failure == "teardown" and self.endpoint == "alice":
                raise RuntimeError("teardown failed")

    launchers = [Launcher(endpoint) for endpoint in endpoints]
    monkeypatch.setattr(conftest, "PeerRelay", open_relay)
    monkeypatch.setattr(conftest, "peer_launchers", lambda config, count: launchers)
    monkeypatch.setattr(conftest, "wait_for_ready", lambda *args, **kwargs: None)
    config = SimpleNamespace(getoption=lambda option: 30)
    request = SimpleNamespace(node=SimpleNamespace())
    token = deadline.set("setup")
    try:
        with pytest.raises(RuntimeError, match=f"{failure} failed") if failure else nullcontext():
            with conftest.running_peers(config, tmp_path, request, set(), {"debounce": 42}, count) as peers:
                assert failure != "startup"
                *clients, active_relay = peers
                assert active_relay is relay and relay.open
                assert [request.node.peer_launchers[client] for client in clients] == launchers
                assert [client.base_url for client in clients] == [
                    f"http://127.0.0.1:{launcher.port}" for launcher in launchers
                ]
                deadline.set("cleanup")
    finally:
        deadline.reset(token)

    assert len({launcher.port for launcher in launchers}) == count
    assert all(launcher.stops == 1 for launcher in launchers)
    assert not relay.open


def test_concurrent_readiness_rejects_reused_run_id(tmp_path):
    ready = Barrier(2, timeout=5)
    seen_runs = set()
    health = {"ready": True, "apiVersion": 1, "peerTransport": "socket",
              "profileState": "needsProfile", "runID": "duplicate"}
    client = SimpleNamespace(
        request=lambda *args, **kwargs: SimpleNamespace(status_code=200, text=""),
        expect=lambda response, status: health,
    )

    def check():
        ready.wait()
        return conftest.wait_for_ready(client, 5, tmp_path, seen_runs, transport="socket")

    with pytest.raises(AssertionError, match="reused a prior process run ID"):
        conftest.run_peer_tasks([check, check])
    assert seen_runs == {"duplicate"}
