"""Launch an already-installed Debug app. Never build, install, or boot devices."""
from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess


class IOSLauncher:
    def __init__(self, device: str, bundle_id: str):
        self.bundle_id = bundle_id
        result = self._simctl("list", "devices", "--json")
        devices = [d for group in json.loads(result.stdout)["devices"].values() for d in group]
        matches = [d for d in devices if d["state"] == "Booted" and d.get("isAvailable", True)
                   and (device == "booted" or d["udid"] == device)]
        if len(matches) != 1:
            raise RuntimeError("Select one booted simulator with --ios-device <UDID>. "
                               "The default requires exactly one booted simulator.")
        self.device = matches[0]["udid"]
        self._simctl("get_app_container", self.device, self.bundle_id, "app")

    @staticmethod
    def _simctl(*arguments: str, env: dict | None = None, check: bool = True):
        result = subprocess.run(["xcrun", "simctl", *arguments], env=env, capture_output=True,
                                text=True, timeout=30)
        if check and result.returncode:
            raise RuntimeError(f"simctl {' '.join(arguments)} failed:\n{result.stderr}\n{result.stdout}")
        return result

    def start(self, port: int, log_directory: Path, *, transport_environment: dict[str, str] | None = None) -> None:
        env = os.environ.copy()
        for key in ("PEERS_TEST_RELAY_HOST", "PEERS_TEST_RELAY_PORT", "PEERS_TEST_RELAY_TOKEN", "PEERS_TEST_ENDPOINT",
                    "PEERS_TEST_SYNC_DEBOUNCE", "PEERS_TEST_SYNC_MAXIMUM_WAIT", "PEERS_TEST_SYNC_FALLBACK"):
            env.pop("SIMCTL_CHILD_" + key, None)
        env["SIMCTL_CHILD_PEERS_TEST_MODE"] = "1"
        env["SIMCTL_CHILD_PEERS_TEST_HTTP_PORT"] = str(port)
        for key, value in (transport_environment or {}).items():
            env["SIMCTL_CHILD_" + key] = value
        self._simctl("launch", "--terminate-running-process",
                     f"--stdout={log_directory / 'app.stdout.log'}",
                     f"--stderr={log_directory / 'app.stderr.log'}",
                     self.device, self.bundle_id, env=env)

    def stop(self) -> None:
        # Already stopped/crashed is an acceptable cleanup outcome. Command
        # execution failures (missing tool or timeout) still surface to pytest.
        self._simctl("terminate", self.device, self.bundle_id, check=False)
