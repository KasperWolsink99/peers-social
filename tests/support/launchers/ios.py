"""Launch an already-installed Debug app. Never build, install, or boot devices."""
from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import shutil
import uuid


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
        self._namespace: str | None = None
        self._environment: dict[str, str] | None = None
        self._log_directory: Path | None = None

    @staticmethod
    def _simctl(*arguments: str, env: dict | None = None, check: bool = True):
        # Simulator process transitions can stall while other devices are booting.
        timeout = 90 if arguments[0] in {"launch", "terminate"} else 30
        result = subprocess.run(["xcrun", "simctl", *arguments], env=env, capture_output=True,
                                text=True, timeout=timeout)
        if check and result.returncode:
            raise RuntimeError(f"simctl {' '.join(arguments)} failed:\n{result.stderr}\n{result.stdout}")
        return result

    def start(self, port: int, log_directory: Path, *, transport_environment: dict[str, str] | None = None) -> None:
        if self._namespace is not None:
            raise RuntimeError("Stop the previous iOS instance before starting another.")
        self._namespace = str(uuid.uuid4())
        self._log_directory = log_directory
        log_directory.mkdir(parents=True, exist_ok=True)
        env = os.environ.copy()
        for key in ("PEERS_TEST_RELAY_HOST", "PEERS_TEST_RELAY_PORT", "PEERS_TEST_RELAY_TOKEN", "PEERS_TEST_ENDPOINT",
                    "PEERS_TEST_SYNC_DEBOUNCE", "PEERS_TEST_SYNC_MAXIMUM_WAIT", "PEERS_TEST_SYNC_FALLBACK",
                    "PEERS_TEST_SYNC_INACTIVITY"):
            env.pop("SIMCTL_CHILD_" + key, None)
        env["SIMCTL_CHILD_PEERS_TEST_MODE"] = "1"
        env["SIMCTL_CHILD_PEERS_TEST_HTTP_PORT"] = str(port)
        for key, value in (transport_environment or {}).items():
            env["SIMCTL_CHILD_" + key] = value
        env["SIMCTL_CHILD_PEERS_TEST_NAMESPACE"] = self._namespace
        self._environment = env
        self._launch()

    def _launch(self) -> None:
        log_directory = self._log_directory
        self._simctl("launch", "--terminate-running-process",
                     f"--stdout={log_directory / 'app.stdout.log'}",
                     f"--stderr={log_directory / 'app.stderr.log'}",
                     self.device, self.bundle_id, env=self._environment)

    def restart(self, *, missing_image: bytes | None = None) -> None:
        """Restart the process while preserving this test's database, key, port, and logs."""
        if self._namespace is None or self._environment is None:
            raise RuntimeError("No running iOS test instance")
        if missing_image is not None:
            self._simctl("terminate", self.device, self.bundle_id)
            container = Path(self._simctl("get_app_container", self.device, self.bundle_id, "data").stdout.strip())
            directory = container / "Library" / "Application Support" / "PeersHTTPTests" / self._namespace
            (directory / "Images" / missing_image.hex()).unlink()
        self._launch()

    def stop(self) -> None:
        try:
            # Already stopped/crashed is an acceptable cleanup outcome.
            self._simctl("terminate", self.device, self.bundle_id, check=False)
            if self._namespace is not None:
                container = Path(self._simctl(
                    "get_app_container", self.device, self.bundle_id, "data").stdout.strip())
                # Delete only our generated namespace, never the app's normal data.
                directory = container / "Library" / "Application Support" / "PeersHTTPTests" / self._namespace
                if directory.exists():
                    shutil.rmtree(directory)
        finally:
            self._namespace = None
            self._environment = None
            self._log_directory = None
