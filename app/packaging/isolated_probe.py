#!/usr/bin/env python3
"""Drive the bundled native service through one conversion of every scan kind
and one C-41 and one ECN-2 calibration on synthetic charts.

Usage: isolated_probe.py SERVICE RESOURCES WORK PROFILE

SERVICE runs under sandbox-exec with PROFILE; WORK holds the inputs made by
isolated_inputs.py, the isolated HOME, the settings, the log and the fake
build tools. Prints PROBE_OK when every flow completes.
"""
import json
import os
import queue
import subprocess
import sys
import threading
import time
from pathlib import Path

CONVERT_KINDS = ("pixelshift", "superpixel", "long", "tiff")
SCAN_MODES = {
    "pixelshift": "pixelshift",
    "superpixel": "superpixel",
    "long": "pixelshift_long",
    "tiff": "pixelshift",
}
CALIBRATIONS = {
    "c41": {"stock": "portra400", "sensor": "Canon_EOS_R5"},
    "ecn2": {"stock": "50D", "sensor": "Canon_EOS_R5"},
}


class ProbeError(Exception):
    pass


def lookup(data, path):
    value = data
    for part in path.split("."):
        if isinstance(value, dict) and part in value:
            value = value[part]
        elif isinstance(value, list):
            try:
                value = value[int(part)]
            except (ValueError, IndexError):
                return None
        else:
            return None
    return value


class Service:
    def __init__(self, service, resources, work, profile):
        self.work = Path(work)
        self.resources = Path(resources)
        self.messages = []
        self.latest = {}
        self.condition = threading.Condition()
        self.stderr = []
        self.next_id = 0
        self.home = self.work / "home"
        self.tmp = self.work / "tmp"
        self.home.mkdir(parents=True, exist_ok=True)
        self.tmp.mkdir(parents=True, exist_ok=True)
        env = {
            "HOME": str(self.home),
            "TMPDIR": str(self.tmp),
            "PATH": "%s:%s:/usr/bin:/bin" % (
                self.work / "fakebin", self.resources / "bin"),
            "FILMSCAN_PROJECT": str(self.resources / "project"),
            "FILMSCAN_CALIB_PACKS": str(self.resources / "calibration"),
            "FILMSCAN_SETTINGS": str(self.work / "settings.json"),
            "FILMSCAN_LOG": str(self.work / "filmscan.log"),
        }
        self.proc = subprocess.Popen(
            ["/usr/bin/sandbox-exec", "-f", str(profile), str(service)],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, encoding="utf-8",
            env=env, cwd=str(self.tmp), bufsize=1)
        threading.Thread(target=self._read_out, daemon=True).start()
        threading.Thread(target=self._read_err, daemon=True).start()

    def _read_out(self):
        for line in self.proc.stdout:
            line = line.strip()
            if not line:
                continue
            try:
                message = json.loads(line)
            except ValueError:
                continue
            with self.condition:
                self.messages.append(message)
                if (isinstance(message, dict)
                        and message.get("event") == "snapshot"
                        and isinstance(message.get("flow"), str)):
                    self.latest[message["flow"]] = message.get("data")
                self.condition.notify_all()

    def _read_err(self):
        for line in self.proc.stderr:
            self.stderr.append(line.rstrip("\n"))

    def stderr_tail(self, count=12):
        return "\n".join(self.stderr[-count:])

    def send(self, op, args=None):
        self.next_id += 1
        rid = self.next_id
        request = {"id": rid, "op": op}
        if args is not None:
            request["args"] = args
        self.proc.stdin.write(json.dumps(request) + "\n")
        self.proc.stdin.flush()
        deadline = time.monotonic() + 60
        with self.condition:
            while True:
                for message in self.messages:
                    if message.get("id") == rid and "ok" in message:
                        if not message.get("ok"):
                            raise ProbeError("%s failed: %s\n%s" % (
                                op, message.get("error"),
                                (message.get("traceback") or "")[-1500:]))
                        return message.get("result")
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise ProbeError("no response to %s; stderr=%s"
                                     % (op, self.stderr_tail()))
                if self.proc.poll() is not None and not self.messages:
                    raise ProbeError("service exited (%r) before answering %s; "
                                     "stderr=%s" % (self.proc.returncode, op,
                                                    self.stderr_tail()))
                self.condition.wait(remaining)

    def wait_snapshot(self, flow, match, timeout, label):
        deadline = time.monotonic() + timeout
        with self.condition:
            while True:
                data = self.latest.get(flow)
                if isinstance(data, dict) and all(
                        lookup(data, key) == value for key, value in match.items()):
                    return data
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    current = self.latest.get(flow)
                    keys = sorted(current)[:40] if isinstance(current, dict) else current
                    raise ProbeError("timed out waiting for %s (%s %r); "
                                     "flow keys=%r; stderr=%s"
                                     % (label, flow, match, keys,
                                        self.stderr_tail()))
                if self.proc.poll() is not None:
                    raise ProbeError("service exited (%r) waiting for %s; stderr=%s"
                                     % (self.proc.returncode, label,
                                        self.stderr_tail()))
                self.condition.wait(remaining)

    def close(self):
        try:
            self.proc.stdin.close()
        except OSError:
            pass
        try:
            code = self.proc.wait(timeout=60)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            code = self.proc.wait(timeout=5)
        if code != 0:
            raise ProbeError("service exit code %r; stderr=%s"
                             % (code, self.stderr_tail()))
        if any("Traceback" in line for line in self.stderr):
            raise ProbeError("traceback on service stderr: %s" % self.stderr_tail())


def wait_ready(service):
    deadline = time.monotonic() + 60
    with service.condition:
        while True:
            for message in service.messages:
                if message.get("event") == "ready":
                    if message.get("protocol") != 1:
                        raise ProbeError("ready protocol: %r" % message.get("protocol"))
                    return message
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise ProbeError("service did not send ready; stderr=%s"
                                 % service.stderr_tail())
            service.condition.wait(remaining)


def convert(service, work, kind):
    folder = work / "inputs" / "scan" / kind
    mode = SCAN_MODES[kind]
    service.send("app.open_scan_folder", {"path": str(folder)})
    service.wait_snapshot("convert", {
        "setup.settled": True,
        "setup.preflight_loading": False,
        "setup.roll_checking": False,
    }, 120, "%s setup" % kind)
    service.send("convert.set_scan_mode", {"mode": mode})
    service.wait_snapshot("convert", {
        "setup.mode": mode,
        "setup.settled": True,
        "setup.exposures_ready": True,
    }, 120, "%s %s setup" % (kind, mode))
    service.send("convert.set_family", {"family": "negative"})
    service.wait_snapshot("convert", {"setup.start_enabled": True}, 60,
                          "%s start_enabled" % kind)
    service.send("convert.start_conversion")
    service.wait_snapshot("convert", {"ask.kind": "rois"}, 180,
                          "%s rois ask" % kind)
    service.wait_snapshot("convert", {"measure.can_confirm": True}, 180,
                          "%s measure" % kind)
    service.send("convert.confirm_current")
    service.wait_snapshot("convert", {"review.active": True}, 120,
                          "%s review" % kind)
    service.wait_snapshot("app", {"state": "CONVERT_APPROVE"}, 120,
                          "%s approve state" % kind)
    service.send("convert.set_ack", {"checked": True})
    service.send("convert.review_answer", {"action": "bake"})
    service.wait_snapshot("app", {"state": "CONVERT_DONE"}, 300,
                          "%s done state" % kind)
    service.wait_snapshot("convert", {"done.available": True}, 120,
                          "%s done" % kind)
    return kind


def calibrate(service, work, name):
    folder = work / "inputs" / "rolls" / name
    service.send("app.open_roll_folder", {"path": str(folder)})
    service.wait_snapshot("calibrate", {
        "loading_roll": False,
        "decode_error": None,
        "chart_name": "0002.exr",
        "grid_state.text": "Grey order correct",
    }, 180, "%s chart" % name)
    service.send("calibrate.refresh_output_check")
    service.wait_snapshot("calibrate", {"can_run": True}, 60,
                          "%s can_run" % name)
    service.send("calibrate.run_clicked")
    service.wait_snapshot("app", {"state": "CALIBRATE_RUNNING"}, 60,
                          "%s running" % name)
    service.wait_snapshot("calibrate", {
        "job_active": False,
        "results.has_result": True,
    }, 1200, "%s results" % name)
    service.wait_snapshot("app", {"state": "CALIBRATE_RESULTS"}, 60,
                          "%s results state" % name)
    target = folder / "colorchecker_calibration"
    for report in ("report.json", "report.html"):
        path = target / report
        if not path.is_file() or path.stat().st_size == 0:
            raise ProbeError("%s calibration did not write %s" % (name, path))
    return name


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) != 4:
        print("usage: isolated_probe.py SERVICE RESOURCES WORK PROFILE", file=sys.stderr)
        return 2
    service_path, resources, work, profile = argv
    work = Path(work)
    settings = {
        "library": str(work / "library"),
        "camera": "Nikon_D850",
        "scan_light": "cutenew_rgb_pro",
        "setup_completed": True,
        "recent_rolls": [],
        "skip_clean_review": False,
        "workers": 1,
    }
    (work / "settings.json").write_text(json.dumps(settings), encoding="utf-8")
    service = Service(service_path, resources, work, profile)
    try:
        ready = wait_ready(service)
        service.send("ping")
        service.wait_snapshot("app", {}, 1, "app snapshot")
        done = [convert(service, work, kind) for kind in CONVERT_KINDS]
        print("CONVERT_OK %s" % ",".join(done), flush=True)
        calibrated = [calibrate(service, work, name) for name in CALIBRATIONS]
        print("CALIBRATE_OK %s" % ",".join(calibrated), flush=True)
        service.close()
    except ProbeError as exc:
        try:
            service.proc.kill()
        except Exception:
            pass
        print("FAIL: %s" % exc, file=sys.stderr)
        return 1
    print("PROBE_OK", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
