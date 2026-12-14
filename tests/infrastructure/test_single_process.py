from contextlib import contextmanager
from types import SimpleNamespace
from unittest.mock import Mock

import pytest
import requests

import conftest


@pytest.mark.parametrize("failure", ["timeout", "wrong-run", "dirty", "failed-case"])
def test_single_process_reuses_then_recovers(monkeypatch, failure):
    events = []
    health = {"apiVersion": 1, "ready": True, "peerTransport": "disabled",
              "profileState": "needsProfile", "runID": "first"}

    @contextmanager
    def launch(launcher, config, directory, seen_runs):
        events.append(("start", directory))
        try:
            yield SimpleNamespace(run_id=directory, reset=Mock(return_value=health))
        finally:
            events.append(("stop", directory))

    monkeypatch.setattr(conftest, "running_app", launch)
    process = conftest.SingleProcess()
    first = process.acquire(None, None, "first", set())
    assert process.acquire(None, None, "second", set()) is first
    first.reset.assert_called_once_with()
    if failure == "timeout":
        first.reset.side_effect = requests.Timeout()
    elif failure == "wrong-run":
        first.reset.return_value = dict(health, runID="unexpected")
    elif failure == "dirty":
        first.reset.return_value = dict(health, profileState="ready")
    else:
        process.failed = True
    assert process.acquire(None, None, "third", set()) is not first
    process.stop()
    assert events == [("start", "first"), ("stop", "first"), ("start", "third"), ("stop", "third")]
