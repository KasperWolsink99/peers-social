"""One monotonic budget per pytest item, shared with copied worker contexts."""
from __future__ import annotations

from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import dataclass
import signal
import threading
from time import monotonic


@dataclass(frozen=True)
class Phase:
    end: float
    message: str

    def expire(self, *_):
        raise AssertionError(self.message)


_current: ContextVar[Phase | None] = ContextVar("peers_phase", default=None)


def remaining() -> float | None:
    phase = _current.get()
    return None if phase is None else max(0.0, phase.end - monotonic())


def check() -> None:
    phase = _current.get()
    if phase is not None and monotonic() >= phase.end:
        phase.expire()


def end_after(seconds: float) -> float:
    phase = _current.get()
    end = monotonic() + seconds
    return end if phase is None else min(end, phase.end)


@contextmanager
def polling_until(end: float, seconds: float):
    """Nested HTTP reads share the poll deadline, even across multiple requests."""
    outer = _current.get()
    if outer is not None and outer.end <= end:
        yield
        return
    token = _current.set(Phase(end, f"Polling exceeded {seconds:g}s during a read"))
    try:
        yield
    finally:
        _current.reset(token)


def cap(seconds: float) -> float:
    phase = _current.get()
    if phase is None:
        return seconds
    left = phase.end - monotonic()
    if left <= 0:
        phase.expire()
    return min(seconds, left)


class Budget:
    def __init__(self, seconds: float):
        self.seconds = seconds
        self.end = monotonic() + seconds
        self.reserve = min(15.0, seconds / 5)

    @contextmanager
    def phase(self, name: str):
        end = self.end if name == "teardown" else self.end - self.reserve
        phase = Phase(end, f"Test deadline reached during {name} ({self.seconds:g}s total, "
                           f"{self.reserve:g}s reserved for teardown)")

        token = _current.set(phase)
        try:
            # Even after a late setup failure pytest must get to run its finalizers.
            if name != "teardown":
                check()
            with _alarm(end, phase.expire):
                yield
            check()
        finally:
            _current.reset(token)


@contextmanager
def _alarm(end, expire):
    # Interrupt blocking calls on serial POSIX runners. Leave an existing timer
    # alone and retain cooperative limits and the phase exit check everywhere.
    if (not hasattr(signal, "setitimer") or threading.current_thread() is not threading.main_thread()
            or signal.getitimer(signal.ITIMER_REAL)[0] or end <= monotonic()):
        yield
        return
    previous = signal.signal(signal.SIGALRM, expire)
    try:
        signal.setitimer(signal.ITIMER_REAL, max(0.000001, end - monotonic()))
        yield
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0)
        signal.signal(signal.SIGALRM, previous)
