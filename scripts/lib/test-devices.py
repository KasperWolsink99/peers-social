"""Start, stop or delete the three reserved Peers devices on one platform."""
import json
from pathlib import Path
import platform
import re
import subprocess
import sys
import time


def output(*args):
    return subprocess.check_output(args, text=True, timeout=30).strip()


def simctl(*args):
    return output("xcrun", "simctl", *args)


def ios(action, name):
    catalog = json.loads(simctl("list", "devices", "--json"))
    matches = [d for runtime, group in catalog["devices"].items() if ".iOS-" in runtime
               for d in group if d["name"] == name]
    if len(matches) > 1:
        raise RuntimeError("Multiple simulators have this name. Rename the duplicate first.")
    if not matches:
        if action != "start":
            return
        runtimes = json.loads(simctl("list", "runtimes", "--json"))["runtimes"]
        available = [r for r in runtimes if r["isAvailable"] and ".iOS-" in r["identifier"]]
        if not available:
            raise RuntimeError("Install an iOS simulator runtime first.")
        runtime = max(available, key=lambda r: tuple(map(int, r["version"].split("."))))
        model = next((t for t in runtime["supportedDeviceTypes"] if t["name"].startswith("iPhone")), None)
        if not model:
            raise RuntimeError("No compatible iPhone simulator type found.")
        udid = simctl("create", name, model["identifier"], runtime["identifier"])
    else:
        udid = matches[0]["udid"]
    if action == "start":
        subprocess.run(["xcrun", "simctl", "bootstatus", udid, "-b"], check=True,
                       stdout=sys.stderr, timeout=300)
        return udid
    if matches[0]["state"] != "Shutdown":
        simctl("shutdown", udid)
    if action == "clean":
        simctl("delete", udid)


def emulator_serials():
    return [line.split()[0] for line in output("adb", "devices").splitlines()
            if line.startswith("emulator-")]


def running_avd(name):
    for serial in emulator_serials():
        reply = output("adb", "-s", serial, "emu", "avd", "name").splitlines()
        if reply and reply[0] == name:
            return serial
    return None


def android(action, name):
    serial = running_avd(name)
    if action != "start":
        if serial:
            output("adb", "-s", serial, "emu", "kill")
            for _ in range(60):
                if serial not in emulator_serials():
                    break
                time.sleep(0.5)
            else:
                raise RuntimeError("Timed out waiting for emulator shutdown.")
        if action == "clean" and name in output("emulator", "-list-avds").splitlines():
            output("avdmanager", "delete", "avd", "--name", name)
        return

    process = None
    if not serial:
        if name not in output("emulator", "-list-avds").splitlines():
            abi = "arm64-v8a" if platform.machine() in ("arm64", "aarch64") else "x86_64"
            subprocess.run(["avdmanager", "create", "avd", "--name", name, "--package",
                            f"system-images;android-35;google_apis;{abi}"],
                           input="no\n", text=True, stdout=sys.stderr, check=True)
            # Keep the data partition small without changing existing AVDs.
            listing = output("avdmanager", "list", "avd")
            sections = re.split(r"^\s*Name: ", listing, flags=re.MULTILINE)
            section = next((s for s in sections if s.partition("\n")[0].strip() == name), "")
            match = re.search(r"^\s*Path: (.+)$", section, re.MULTILINE)
            if match:
                config = Path(match[1].strip()) / "config.ini"
                settings = [line for line in config.read_text().splitlines()
                            if line.partition("=")[0].strip() != "disk.dataPartition.size"]
                config.write_text("\n".join([*settings, "disk.dataPartition.size=2G", ""]))
            else:
                print(f"{name}: using default partition size", file=sys.stderr)
        # Let the emulator select a free port and discover its serial by AVD name.
        log = Path("build/test-logs") / f"{name}.log"
        log.parent.mkdir(parents=True, exist_ok=True)
        with log.open("w") as stream:
            process = subprocess.Popen(
                ["emulator", "-avd", name, "-no-window", "-no-boot-anim", "-no-snapshot"],
                start_new_session=True, stdin=subprocess.DEVNULL, stdout=stream, stderr=stream)
    deadline = time.monotonic() + 300
    try:
        while time.monotonic() < deadline:
            if process and process.poll() is not None:
                raise RuntimeError(f"Emulator exited before boot completed. See {log}.")
            serial = serial or running_avd(name)
            if serial:
                ready = subprocess.run(["adb", "-s", serial, "shell", "getprop", "sys.boot_completed"],
                                       capture_output=True, text=True, timeout=15)
                if ready.stdout.strip() == "1":
                    return serial
            time.sleep(2)
        raise RuntimeError("Timed out waiting for emulator boot.")
    except BaseException:
        if process and process.poll() is None:
            process.terminate()
        raise


if __name__ == "__main__":
    action, system, slot = sys.argv[1:]
    if action not in ("start", "stop", "clean") or slot not in ("", "1", "2", "3"):
        sys.exit("Invalid device action or slot.")
    manage = {"android": android, "ios": ios}[system]
    failed = False
    for number in [slot] if slot else ["1", "2", "3"]:
        name = f"peers_test_{number}"
        print(f"{system} {action} {name}", file=sys.stderr)
        try:
            identifier = manage(action, name)
            if identifier:
                print(identifier)
        except (OSError, RuntimeError, subprocess.SubprocessError) as error:
            print(f"{name}: {error}", file=sys.stderr)
            failed = True
            if action == "start":
                break
    sys.exit(int(failed))
