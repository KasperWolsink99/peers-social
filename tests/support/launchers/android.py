"""Launch an installed Debug APK through adb; never build, install, or boot devices."""
from __future__ import annotations

from pathlib import Path
import re
import shlex
import subprocess
import uuid

from support import deadline
from support.cleanup import Cleanup


class AndroidLauncher:
    DEVICE_PORT = 8765

    def __init__(self, device: str | None, bundle_id: str):
        if not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+", bundle_id):
            raise ValueError("Invalid Android application ID")
        self.bundle_id = bundle_id
        result = subprocess.run(["adb", "devices"], capture_output=True, text=True,
                                timeout=deadline.cap(30), check=True)
        devices = [parts[0] for line in result.stdout.splitlines()[1:]
                   if len(parts := line.split()) >= 2 and parts[1] == "device"]
        matches = [serial for serial in devices if device is None or serial == device]
        if len(matches) != 1:
            raise RuntimeError("Select one online Android emulator/device with --android-device <serial>. "
                               "The default requires exactly one online device.")
        self.device = matches[0]
        # run-as both checks installation and rejects non-debuggable APKs.
        self._adb("shell", "run-as", self.bundle_id, "pwd")
        self._transport_environment: dict[str, str] = {}
        self._reverse_port: int | None = None
        self._port: int | None = None
        self._namespace: str | None = None
        self._log_process: subprocess.Popen | None = None
        self._log_stream = None

    def _adb(self, *arguments: str, check: bool = True, timeout: float | None = None):
        result = subprocess.run(["adb", "-s", self.device, *arguments], capture_output=True,
                                text=True, timeout=deadline.cap(30) if timeout is None else timeout)
        if check and result.returncode:
            raise RuntimeError(f"adb {' '.join(arguments)} failed:\n{result.stderr}\n{result.stdout}")
        return result

    def start(self, port: int, log_directory: Path, *, transport_environment: dict[str, str] | None = None) -> None:
        if self._namespace is not None:
            raise RuntimeError("Stop the previous Android instance before starting another.")
        self._namespace = str(uuid.uuid4())
        self._transport_environment = dict(transport_environment or {})
        relay_keys = {"PEERS_TEST_RELAY_HOST", "PEERS_TEST_RELAY_PORT", "PEERS_TEST_RELAY_TOKEN", "PEERS_TEST_ENDPOINT"}
        supplied = relay_keys.intersection(self._transport_environment)
        if supplied and supplied != relay_keys:
            raise ValueError("Complete relay configuration is required")
        if supplied:
            relay_port = int(self._transport_environment["PEERS_TEST_RELAY_PORT"])
            if not 1 <= relay_port <= 65535:
                raise ValueError("Invalid relay port")
            if self._transport_environment["PEERS_TEST_RELAY_HOST"] != "127.0.0.1":
                raise ValueError("adb reverse requires the loopback relay host")
            self._adb("reverse", "--no-rebind", f"tcp:{relay_port}", f"tcp:{relay_port}")
            self._reverse_port = relay_port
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
        extras = []
        for key, value in self._transport_environment.items():
            if key not in {"PEERS_TEST_RELAY_HOST", "PEERS_TEST_RELAY_PORT", "PEERS_TEST_RELAY_TOKEN", "PEERS_TEST_ENDPOINT",
                           "PEERS_TEST_SYNC_DEBOUNCE", "PEERS_TEST_SYNC_MAXIMUM_WAIT", "PEERS_TEST_SYNC_FALLBACK",
                           "PEERS_TEST_SYNC_INACTIVITY"}:
                raise ValueError(f"Unsupported Android test configuration: {key}")
            if not isinstance(value, str) or not value or "\0" in value:
                raise ValueError(f"Invalid Android intent extra: {key}")
            extras.extend(("--es", key, shlex.quote(value)))
        result = self._adb("shell", "am", "start", "-W", "-n",
                           f"{self.bundle_id}/nl.kasperwolsink.peers.app.MainActivity",
                           "--ez", "PEERS_TEST_MODE", "true",
                           "--ei", "PEERS_TEST_HTTP_PORT", str(self.DEVICE_PORT),
                           "--es", "PEERS_TEST_NAMESPACE", self._namespace, *extras)
        if "Error:" in result.stdout or "Error:" in result.stderr:
            raise RuntimeError(f"Android activity did not start:\n{result.stdout}\n{result.stderr}")

    def restart(self, *, missing_image: bytes | None = None) -> None:
        """Restart the process while preserving this test's database, key, port, and logs."""
        if self._namespace is None or self._port is None:
            raise RuntimeError("No running Android test instance")
        self._adb("shell", "am", "force-stop", self.bundle_id)
        if missing_image is not None:
            self._adb("shell", "run-as", self.bundle_id, "rm",
                      f"no_backup/PeersHTTPTests/{self._namespace}/Images/{missing_image.hex()}")
        self._launch()

    def stop(self) -> None:
        cleanup = Cleanup()
        commands = []
        if self._namespace is not None:
            commands.append(("shell", "am", "force-stop", self.bundle_id))
            # Never clear package data: delete only our generated test namespace.
            commands.append(("shell", "run-as", self.bundle_id, "rm", "-rf",
                             f"no_backup/PeersHTTPTests/{self._namespace}"))
        if self._port is not None:
            commands.append(("forward", "--remove", f"tcp:{self._port}"))
        if self._reverse_port is not None:
            commands.append(("reverse", "--remove", f"tcp:{self._reverse_port}"))

        process = self._log_process
        try:
            for index, command in enumerate(commands):
                with cleanup.attempt("adb " + " ".join(command)):
                    steps = len(commands) - index + int(process is not None)
                    self._adb(*command, timeout=cleanup.timeout(steps))
            if process is not None:
                with cleanup.attempt("terminate logcat"):
                    process.terminate()
                    try:
                        process.wait(timeout=cleanup.timeout(2))
                    except subprocess.TimeoutExpired:
                        pass  # Escalate below.
                if process.returncode is None:
                    with cleanup.attempt("kill logcat"):
                        process.kill()
                        process.wait(timeout=cleanup.timeout())
            if self._log_stream is not None:
                with cleanup.attempt("close logcat stream"):
                    self._log_stream.close()
        finally:
            self._reverse_port = None
            self._transport_environment = {}
            self._namespace = self._port = self._log_process = self._log_stream = None
        cleanup.finish(f"Android {self.device}")
