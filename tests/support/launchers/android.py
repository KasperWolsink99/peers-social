"""Launch an installed Debug APK through adb; never build, install, or boot devices."""
from __future__ import annotations

from pathlib import Path
import re
import subprocess
import uuid


class AndroidLauncher:
    DEVICE_PORT = 8765

    def __init__(self, device: str | None, bundle_id: str):
        if not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+", bundle_id):
            raise ValueError("Invalid Android application ID")
        self.bundle_id = bundle_id
        result = subprocess.run(["adb", "devices"], capture_output=True, text=True, timeout=30, check=True)
        devices = [parts[0] for line in result.stdout.splitlines()[1:]
                   if len(parts := line.split()) >= 2 and parts[1] == "device"]
        matches = [serial for serial in devices if device is None or serial == device]
        if len(matches) != 1:
            raise RuntimeError("Select one online Android emulator/device with --android-device <serial>. "
                               "The default requires exactly one online device.")
        self.device = matches[0]
        # run-as both checks installation and rejects non-debuggable APKs.
        self._adb("shell", "run-as", self.bundle_id, "pwd")
        self._port: int | None = None
        self._namespace: str | None = None
        self._log_process: subprocess.Popen | None = None
        self._log_stream = None

    def _adb(self, *arguments: str, check: bool = True):
        result = subprocess.run(["adb", "-s", self.device, *arguments], capture_output=True,
                                text=True, timeout=30)
        if check and result.returncode:
            raise RuntimeError(f"adb {' '.join(arguments)} failed:\n{result.stderr}\n{result.stdout}")
        return result

    def start(self, port: int, log_directory: Path, *, transport_environment: dict[str, str] | None = None) -> None:
        if transport_environment:
            raise RuntimeError("Android peer transport is not implemented in the local content milestone.")
        if self._namespace is not None:
            raise RuntimeError("Stop the previous Android instance before starting another.")
        self._namespace = str(uuid.uuid4())
        self._adb("shell", "am", "force-stop", self.bundle_id)
        # Do not replace another developer's forwarding rule.
        self._adb("forward", "--no-rebind", f"tcp:{port}", f"tcp:{self.DEVICE_PORT}")
        self._port = port
        log_directory.mkdir(parents=True, exist_ok=True)
        self._log_stream = (log_directory / "app.logcat.log").open("w")
        self._log_process = subprocess.Popen(
            ["adb", "-s", self.device, "logcat", "-v", "threadtime", "-T", "1",
             "Peers:V", "AndroidRuntime:V", "ActivityTaskManager:I", "*:S"],
            stdout=self._log_stream, stderr=subprocess.STDOUT,
        )
        self._launch()

    def _launch(self) -> None:
        result = self._adb("shell", "am", "start", "-W", "-n",
                           f"{self.bundle_id}/nl.kasperwolsink.peers.app.MainActivity",
                           "--ez", "PEERS_TEST_MODE", "true",
                           "--ei", "PEERS_TEST_HTTP_PORT", str(self.DEVICE_PORT),
                           "--es", "PEERS_TEST_NAMESPACE", self._namespace)
        if "Error:" in result.stdout or "Error:" in result.stderr:
            raise RuntimeError(f"Android activity did not start:\n{result.stdout}\n{result.stderr}")

    def restart(self) -> None:
        """Restart the process while preserving this test's database, key, port, and logs."""
        if self._namespace is None or self._port is None:
            raise RuntimeError("No running Android test instance")
        self._adb("shell", "am", "force-stop", self.bundle_id)
        self._launch()

    def stop(self) -> None:
        errors = []
        try:
            if self._namespace is not None:
                # Never clear package data: delete only our generated test namespace.
                try:
                    self._adb("shell", "am", "force-stop", self.bundle_id)
                    self._adb("shell", "run-as", self.bundle_id, "rm", "-rf",
                              f"no_backup/PeersHTTPTests/{self._namespace}")
                except Exception as error:
                    errors.append(error)
            if self._port is not None:
                try:
                    self._adb("forward", "--remove", f"tcp:{self._port}")
                except Exception as error:
                    errors.append(error)
        finally:
            if self._log_process is not None:
                self._log_process.terminate()
                try:
                    self._log_process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    self._log_process.kill()
                    self._log_process.wait(timeout=5)
            if self._log_stream is not None:
                self._log_stream.close()
            self._namespace = self._port = self._log_process = self._log_stream = None
        if errors:
            raise RuntimeError("Android cleanup failed: " + "; ".join(map(str, errors)))
