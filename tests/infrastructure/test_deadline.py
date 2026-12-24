from contextlib import nullcontext
from contextvars import Context, copy_context
from unittest.mock import Mock

import pytest

from support import client, deadline


@pytest.fixture
def clock(monkeypatch):
    now = [0.0]

    def advance(seconds):
        now[0] += seconds

    monkeypatch.setattr(deadline, "monotonic", lambda: now[0])
    monkeypatch.setattr(deadline, "_alarm", lambda *_: nullcontext())
    monkeypatch.setattr(client, "time", Mock(monotonic=deadline.monotonic, sleep=Mock(side_effect=advance)))
    return advance


def test_setup_and_call_share_time_and_leave_teardown_reserve(clock):
    budget = deadline.Budget(90)
    with budget.phase("setup"):
        assert deadline.remaining() == 75
        worker = copy_context()
        clock(30)
    with pytest.raises(AssertionError, match="during call"):
        with budget.phase("call"):
            assert deadline.remaining() == worker.run(deadline.remaining) == 45
            clock(45)
    with budget.phase("teardown"):
        assert deadline.remaining() == 15
        assert worker.run(deadline.remaining) == 0
    assert Context().run(deadline.remaining) is None


@pytest.mark.parametrize("phase", ["setup", "call", "teardown"])
def test_overrun_reports_phase_and_restores_context(clock, phase):
    elapsed = 10 if phase == "teardown" else 8
    with deadline.Budget(90).phase("call"):
        with pytest.raises(AssertionError, match=f"during {phase}"):
            with deadline.Budget(10).phase(phase):
                clock(elapsed)
        assert deadline.remaining() == 75 - elapsed


def test_http_requests_use_smaller_of_request_and_remaining_time(clock, monkeypatch):
    app = client.AppClient("http://localhost")
    request = Mock()
    monkeypatch.setattr(app.session, "request", request)
    try:
        with deadline.Budget(10).phase("setup"):
            app.request("GET", "/health", timeout=1)
            clock(5)
            app.request("GET", "/health")
            assert [call.kwargs["timeout"] for call in request.call_args_list] == [1, 3]
    finally:
        app.close()


def test_polling_stops_at_remaining_budget(clock):
    read = Mock(return_value=False)
    with pytest.raises(AssertionError, match="during call"):
        with deadline.Budget(10).phase("call"):
            clock(7.98)
            client.wait_until(read, bool, timeout=15)
    read.assert_called_once()
    client.time.sleep.assert_called_once_with(pytest.approx(0.02))


def test_poll_reads_share_shorter_deadline_and_restore_case_budget(clock, monkeypatch):
    app = client.AppClient("http://localhost")
    request = Mock()
    monkeypatch.setattr(app.session, "request", request)

    def read():
        app.request("GET", "/peers")
        clock(2)
        return app.request("GET", "/feed")

    try:
        with deadline.Budget(90).phase("call"):
            client.wait_until(read, bool, timeout=3)
            app.request("GET", "/health")
            assert [call.kwargs["timeout"] for call in request.call_args_list] == [3, 1, 30]
    finally:
        app.close()
