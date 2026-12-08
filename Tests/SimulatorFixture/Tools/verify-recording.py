"""Live native recording regression; does not launch, interrupt or modify an App.

Requires an explicitly selected booted AVP Simulator, built Roamer, Xcode and ffmpeg.
The only extra processes are the test's own short-lived audio sources.
"""
import argparse
import array
import contextlib
import json
import math
import signal
import subprocess
import time
import wave
from pathlib import Path


def run(*args):
    return subprocess.check_output([str(a) for a in args], text=True)


def wait_for(predicate, timeout=15):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(0.03)
    raise TimeoutError("condition did not arrive before deadline")


def manifest(directory, name):
    path = directory / name
    return json.loads(path.read_text()) if path.exists() else {}


class Tone:
    def __init__(self, root, executable, label, frequency, seconds, udid=None, device_set=None):
        self.control = root / label
        self.log = root / (label + ".log")
        self.frequency = frequency
        self.udid = udid
        command = [str(executable), str(self.control), str(frequency), str(seconds + 30)]
        if udid:
            command = ["xcrun", "simctl", *(["--set", device_set] if device_set else []),
                       "spawn", udid, *command]
        with self.log.open("w") as log:
            self.process = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT)
        try:
            self.pid, self.ready = self.event("ready")
        except BaseException:
            self.stop()
            raise

    def event(self, name):
        def check():
            for line in self.log.read_text().splitlines():
                fields = line.split()
                if len(fields) == 3 and fields[0] == name:
                    return int(fields[1]), int(fields[2])
            if self.process.poll() is not None:
                raise RuntimeError(self.log.read_text())
        return wait_for(check)

    def play(self):
        Path(str(self.control) + ".play").touch()
        return self.event("playing")[1]

    def stop(self):
        Path(str(self.control) + ".stop").touch()
        try:
            rc = self.process.wait(timeout=8)
        except subprocess.TimeoutExpired:
            self.process.terminate()
            self.process.wait(timeout=8)
            raise RuntimeError("test-owned tone did not stop")
        assert rc == 0, self.log.read_text()


def amplitude(wav, start, hz):
    rate = wav.getframerate()
    wav.setpos(round(start * rate))
    values = array.array("h", wav.readframes(rate))
    samples = values[::wav.getnchannels()]
    assert len(samples) == rate
    # Goertzel/DFT on a one-second integer-frequency window.
    step = 2 * math.pi * hz / rate
    real = sum(value * math.cos(step * i) for i, value in enumerate(samples))
    imag = sum(value * math.sin(step * i) for i, value in enumerate(samples))
    return 2 * math.hypot(real, imag) / rate / 32768


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("roamer", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--device", required=True)
    parser.add_argument("--device-set", type=Path)
    parser.add_argument("--duration", type=int, default=18)
    parser.add_argument("--native", action="store_true")
    args = parser.parse_args()
    assert args.duration >= 18
    root = args.output.resolve()
    root.mkdir(parents=True)
    binary = args.roamer.resolve()
    device_set = str(args.device_set.resolve()) if args.device_set else None
    cli = [str(binary), *(["--device-set", device_set] if device_set else []),
           "--device", args.device]
    run(*cli, "status")
    source = Path(__file__).with_name("recording-audio-source.swift")
    guest, host = root / "guest-tone", root / "host-tone"
    sdk = run("xcrun", "--sdk", "xrsimulator", "--show-sdk-path").strip()
    run("xcrun", "--sdk", "xrsimulator", "swiftc", "-sdk", sdk,
        "-target", "arm64-apple-xros27.0-simulator", source, "-o", guest)
    run("xcrun", "--sdk", "macosx", "swiftc", source, "-o", host)
    out = root / "capture"
    with contextlib.ExitStack() as stack:
        def tone(label, frequency, guest_source):
            t = Tone(root, guest if guest_source else host, label, frequency,
                     args.duration, args.device if guest_source else None, device_set)
            stack.callback(t.stop)
            return t

        first = tone("first-guest", 997, True)
        late = tone("late-guest", 1301, True)
        outside = tone("host", 1601, False)
        record_log = root / "roamer.log"
        with record_log.open("w") as log:
            process = subprocess.Popen(
                [*cli, "record", str(args.duration), str(out), "--keep-raw",
                 *(["--native"] if args.native else ["--size", "1280x720", "--fps", "24"])],
                stdout=log, stderr=subprocess.STDOUT)
            def stop_record():
                if process.poll() is None:
                    process.send_signal(signal.SIGINT)
                    process.wait(timeout=15)
            stack.callback(stop_record)

            def ready():
                if process.poll() is not None:
                    raise RuntimeError(record_log.read_text())
                m = manifest(out, "recording.json")
                return m if m.get("state") == "recording" else None
            ready_record = wait_for(ready)
            audio = manifest(out, "audio.json")
            assert ready_record["deviceUDID"] == audio["deviceUDID"] == args.device.upper()
            origin = audio["firstSampleHostTimeNanos"]
            source_pids = {s["pid"] for s in audio["sources"]}
            assert {first.pid, late.pid} <= source_pids
            assert outside.pid not in source_pids

            # Original quiet processes start late and exit before finalization.
            # New guest and host sources play concurrently but must be excluded.
            start = time.monotonic()
            time.sleep(1)
            first_at = first.play()
            outside_at = outside.play()
            replacement = tone("new-guest", 1901, True)
            replacement_at = replacement.play()
            time.sleep(3)
            first.stop()
            outside.stop()
            replacement.stop()
            assert replacement.pid not in source_pids
            print("initial source exits and isolation window complete", flush=True)
            peaks = {"rssKiB": 0, "fileBytes": 0}
            late_started = False
            late_stopped = False
            while process.poll() is None:
                elapsed = time.monotonic() - start
                if not late_started and elapsed >= args.duration - 7:
                    late_at = late.play()
                    late_started = True
                    print("long-lived initial source starts near the end", flush=True)
                if late_started and not late_stopped and elapsed >= args.duration - 3:
                    late.stop()
                    late_stopped = True
                rss = subprocess.run(["ps", "-o", "rss=", "-p", str(process.pid)],
                                     capture_output=True, text=True).stdout.strip()
                if rss:
                    peaks["rssKiB"] = max(peaks["rssKiB"], int(rss))
                peaks["fileBytes"] = max(peaks["fileBytes"], sum(
                    p.stat().st_size for p in out.iterdir() if p.is_file()))
                if elapsed > args.duration + 20:
                    raise TimeoutError("record did not finalize")
                time.sleep(0.25)
            assert process.returncode == 0, record_log.read_text()
            assert late_started

    recording, audio = manifest(out, "recording.json"), manifest(out, "audio.json")
    assert recording["state"] == audio["state"] == "completed"
    assert recording["completionReason"] == "durationReached"
    assert audio["routeBefore"] == audio["routeAfter"]
    assert audio["frameCount"] == args.duration * audio["format"]["sampleRate"]
    assert not (out / "recording.partial.mov").exists()
    assert set(p.name for p in out.iterdir()) == {"recording.mov", "recording.json", "audio.json", "audio.wav"}
    def relative(host_nanos):
        return (host_nanos - origin) / 1e9
    with wave.open(str(out / "audio.wav"), "rb") as wav:
        assert wav.getnframes() == audio["frameCount"]
        pcm = wav.readframes(wav.getnframes())
        overlap = max(map(relative, [first_at, outside_at, replacement_at])) + 0.4
        amplitudes = {
            "initial": amplitude(wav, overlap, first.frequency),
            "host": amplitude(wav, overlap, outside.frequency),
            "newGuest": amplitude(wav, overlap, replacement.frequency),
            "late": amplitude(wav, relative(late_at) + 0.4, late.frequency),
        }
    assert amplitudes["initial"] >= 0.005 and amplitudes["late"] >= 0.005, amplitudes
    for key in ["host", "newGuest"]:
        assert amplitudes[key] <= amplitudes["initial"] * 10 ** (-30 / 20), amplitudes
    decoded = subprocess.check_output(["ffmpeg", "-v", "error", "-i", str(out / "recording.mov"),
                                       "-map", "0:a:0", "-f", "s16le", "-"])
    assert decoded == pcm, (len(decoded), len(pcm))
    probe = json.loads(run("ffprobe", "-v", "error", "-show_streams", "-show_packets",
                           "-show_entries", "stream=index,codec_name,width,height,duration,avg_frame_rate,color_primaries,color_transfer,nb_frames:packet=stream_index,pts,dts,duration",
                           "-of", "json", out / "recording.mov"))
    assert len(probe["streams"]) == 2
    last = {}
    for packet in probe["packets"]:
        index = packet["stream_index"]
        pts, dts = int(packet["pts"]), int(packet["dts"])
        assert int(packet["duration"]) > 0
        if index in last:
            assert pts > last[index][0] and dts > last[index][1]
        last[index] = pts, dts
    for stream in probe["streams"]:
        assert abs(float(stream["duration"]) - args.duration) < 1e-6, stream
    result = {"ready": ready_record["state"], "duration": args.duration,
              "sourcePIDs": sorted(source_pids), "amplitudes": amplitudes,
              "pcmBytes": len(pcm), "peaks": peaks, "streams": probe["streams"],
              "statistics": recording["statistics"], "routeUnchanged": True}
    (root / "verification.json").write_text(json.dumps(result, indent=2))
    print(json.dumps(result, indent=2), flush=True)


if __name__ == "__main__":
    main()
