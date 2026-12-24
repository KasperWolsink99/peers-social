"""Teardown failure paths without a simulator or emulator."""
import subprocess
from unittest.mock import Mock

import pytest

from support import cleanup
from support.launchers.android import AndroidLauncher
from support.launchers.ios import IOSLauncher
from support.relay import PeerRelay


@pytest.mark.parametrize("remaining,budget", [(None, 15), (30, 15), (2, 2), (0, 1)],
                         ids=["no-deadline", "long-budget", "short-budget", "emergency"])
def test_cleanup_shares_one_deadline(monkeypatch, remaining, budget):
    monkeypatch.setattr(cleanup.deadline, "remaining", lambda: remaining)
    now = 100
    monkeypatch.setattr(cleanup, "monotonic", lambda: now)
    plan = cleanup.Cleanup()
    assert plan.timeout(2) == budget / 2
    now += budget / 2
    assert plan.timeout() == budget / 2
    now += budget / 2
    with pytest.raises(TimeoutError, match="cleanup deadline"):
        plan.timeout()


def test_android_cleanup_continues_after_device_and_logcat_errors(monkeypatch):
    launcher = AndroidLauncher.__new__(AndroidLauncher)
    launcher.device, launcher.bundle_id = "emulator", "test.app"
    launcher._namespace, launcher._port, launcher._reverse_port = "run", 1234, 5678
    launcher._log_process = process = Mock(returncode=None)
    process.wait.side_effect = [subprocess.TimeoutExpired("logcat", 1), OSError("reap failed")]
    launcher._log_stream = stream = Mock()
    run = Mock(side_effect=[OSError("stop failed"), Mock(returncode=0), OSError("forward failed"), Mock(returncode=0)])
    monkeypatch.setattr(subprocess, "run", run)

    with pytest.raises(RuntimeError, match="emulator.*stop failed.*forward failed.*reap failed"):
        launcher.stop()

    assert [call.args[0][3:] for call in run.call_args_list] == [
        ["shell", "am", "force-stop", "test.app"],
        ["shell", "run-as", "test.app", "rm", "-rf", "no_backup/PeersHTTPTests/run"],
        ["forward", "--remove", "tcp:1234"],
        ["reverse", "--remove", "tcp:5678"],
    ]
    assert all(0 < call.kwargs["timeout"] <= 15 for call in run.call_args_list + process.wait.call_args_list)
    process.kill.assert_called_once()
    stream.close.assert_called_once()
    launcher.stop()
    assert run.call_count == 4


def test_ios_cleanup_removes_only_test_namespace_after_terminate_timeout(monkeypatch, tmp_path):
    launcher = IOSLauncher.__new__(IOSLauncher)
    launcher.device, launcher.bundle_id, launcher._namespace = "simulator", "test.app", "run"
    run = Mock(side_effect=[subprocess.TimeoutExpired("simctl", 1),
                            Mock(returncode=0, stdout=str(tmp_path)), None])
    monkeypatch.setattr(subprocess, "run", run)

    with pytest.raises(RuntimeError, match="simulator.*terminate app.*TimeoutExpired"):
        launcher.stop()

    directory = tmp_path / "Library" / "Application Support" / "PeersHTTPTests" / "run"
    assert run.call_args.args[0] == ["/bin/rm", "-rf", str(directory)]
    assert all(0 < call.kwargs["timeout"] <= 15 for call in run.call_args_list)
    launcher.stop()
    assert run.call_count == 3


@pytest.mark.parametrize("stderr,expected", [("found nothing to terminate", None),
                                             ("device unavailable", "device unavailable")],
                         ids=["already-stopped", "unexpected-error"])
def test_ios_cleanup_distinguishes_termination_errors(monkeypatch, tmp_path, stderr, expected):
    launcher = IOSLauncher.__new__(IOSLauncher)
    launcher.device, launcher.bundle_id, launcher._namespace = "simulator", "test.app", "run"
    run = Mock(side_effect=[Mock(returncode=1, stderr=stderr, stdout=""),
                            Mock(returncode=0, stdout=str(tmp_path)), None])
    monkeypatch.setattr(subprocess, "run", run)
    if expected:
        with pytest.raises(RuntimeError, match=expected):
            launcher.stop()
    else:
        launcher.stop()
    assert run.call_count == 3


def test_relay_reports_shutdown_failure_and_stuck_thread(monkeypatch):
    relay = PeerRelay()
    relay._loop = Mock()
    relay._thread = Mock()
    relay._thread.is_alive.return_value = True
    future = Mock()
    future.result.side_effect = TimeoutError()

    def submit(coroutine, loop):
        coroutine.close()
        return future

    monkeypatch.setattr("asyncio.run_coroutine_threadsafe", submit)

    with pytest.raises(RuntimeError, match="shutdown clients.*TimeoutError.*thread still running"):
        relay.__exit__()

    future.cancel.assert_called_once()
    relay._loop.call_soon_threadsafe.assert_called_once_with(relay._loop.stop)
    assert 0 < future.result.call_args.kwargs["timeout"] <= 7.5
    assert 0 < relay._thread.join.call_args.kwargs["timeout"] <= 15
