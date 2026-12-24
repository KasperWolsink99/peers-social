"""One teardown budget per app or relay, including failure recovery."""
from contextlib import contextmanager
from time import monotonic

from support import deadline


class Cleanup:
    def __init__(self):
        remaining = deadline.remaining()
        # Even a timed-out scenario needs a chance to release device resources.
        self.end = monotonic() + (15.0 if remaining is None else min(15.0, max(1.0, remaining)))
        self.errors = []

    def timeout(self, steps_left=1):
        """Reserve time for later operations even if this one hangs."""
        remaining = self.end - monotonic()
        if remaining <= 0:
            raise TimeoutError("cleanup deadline expired")
        return remaining / steps_left

    @contextmanager
    def attempt(self, operation):
        try:
            yield
        except Exception as error:
            self.errors.append(f"{operation}: {type(error).__name__}: {error}")

    def finish(self, resource):
        if self.errors:
            raise RuntimeError(f"{resource} cleanup failed: " + "; ".join(self.errors))
