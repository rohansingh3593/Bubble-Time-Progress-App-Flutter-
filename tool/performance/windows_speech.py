"""Measure the unchanged offline PCM decoder in a standalone Windows Dart AOT process."""

import argparse
from collections import Counter
import ctypes
from ctypes import wintypes
from hashlib import file_digest, sha256
import json
import math
import os
from pathlib import Path
import platform
import re
import statistics
import subprocess
import tempfile
from urllib.parse import urljoin, urlparse
from urllib.request import url2pathname
import wave


SOURCE = "lib/services/offline_voice_service.dart"
DECODER = "String transcribeOfflinePcm(Map<String, Object> input) {"
TRANSCRIPT = "Schedule a task to review the project notes tomorrow morning."
VOICE = "Microsoft David Desktop"
MODELS = ("encoder.int8.onnx", "decoder.int8.onnx", "tokens.txt")

SYNTHESIZE = """
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Speech
$speaker = New-Object System.Speech.Synthesis.SpeechSynthesizer
try {
    $speaker.SelectVoice($env:MOMENTUM_PERF_VOICE)
    $speaker.Rate = 0
    $speaker.Volume = 100
    $format = [System.Speech.AudioFormat.SpeechAudioFormatInfo]::new(
        16000, [System.Speech.AudioFormat.AudioBitsPerSample]::Sixteen,
        [System.Speech.AudioFormat.AudioChannel]::Mono)
    $speaker.SetOutputToWaveFile($env:MOMENTUM_PERF_WAV, $format)
    $speaker.Speak($env:MOMENTUM_PERF_TRANSCRIPT)
    $speaker.SetOutputToNull()
} finally {
    $speaker.Dispose()
}
"""

DART_DRIVER = """
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

void main(List<String> args) {
  final [libraries, models, path, warmups, trials] = args;
  final initialRss = ProcessInfo.currentRss;
  DynamicLibrary.open('$libraries/onnxruntime.dll');
  sherpa.initBindings(libraries);
  final input = <String, Object>{
    'path': models,
    'pcm': File(path).readAsBytesSync(),
    'language': 'en',
  };
  final samples = <int>[];
  final outputs = <String>[];
  final setupBeforeDecodingRss = ProcessInfo.currentRss;
  for (var trial = -int.parse(warmups); trial < int.parse(trials); trial++) {
    final timer = Stopwatch()..start();
    final transcript = transcribeOfflinePcm(input);
    timer.stop();
    if (trial < 0) continue;
    samples.add(timer.elapsedMicroseconds);
    outputs.add(transcript);
  }
  stdout.writeln(jsonEncode({
    'samples_us': samples,
    'outputs': outputs,
    'initial_rss_bytes': initialRss,
    'setup_before_decoding_rss_bytes': setupBeforeDecodingRss,
    'final_rss_bytes': ProcessInfo.currentRss,
    'peak_working_set_bytes': ProcessInfo.maxRss,
  }));
}
"""


def extract_decoder(source):
    sample_rate = re.search(r"static const sampleRate = (\d+);", source)
    if sample_rate is None or not source.rstrip().endswith("}"):
        raise ValueError("The decoder sample-rate declaration could not be staged.")
    # This is the final top-level declaration in the service library.
    _, marker, body = source.partition(DECODER)
    if not marker:
        raise ValueError("The production PCM decoder could not be staged.")
    return int(sample_rate[1]), (marker + body).strip()


def word_error_rate(reference, hypothesis):
    reference = re.findall(r"[a-z0-9]+", reference.lower())
    hypothesis = re.findall(r"[a-z0-9]+", hypothesis.lower())
    row = list(range(len(hypothesis) + 1))
    for i, expected in enumerate(reference, 1):
        next_row = [i]
        for j, actual in enumerate(hypothesis, 1):
            next_row.append(
                min(next_row[-1] + 1, row[j] + 1, row[j - 1] + (actual != expected))
            )
        row = next_row
    return row[-1] / len(reference)


def speech_libraries(config_path, dart_version):
    packages = json.loads(config_path.read_text(encoding="utf-8"))["packages"]
    entry, = (row for row in packages if row["name"] == "sherpa_onnx_windows")
    uri = urlparse(urljoin(config_path.as_uri(), entry["rootUri"]))
    arch = "arm64" if "windows_arm64" in dart_version else "x64"
    return Path(url2pathname(uri.path)) / "windows" / arch


def decode(executable, libraries, models, pcm, warmups, trials):
    command = [executable, libraries, models, pcm, str(warmups), str(trials)]
    with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as process:
        try:
            output, _ = process.communicate(timeout=180)
        except subprocess.TimeoutExpired:
            process.kill()
            process.communicate()
            raise
        if process.returncode:
            raise subprocess.CalledProcessError(process.returncode, command)
        # CPython retains the Windows process handle until Popen is released.
        times = [wintypes.FILETIME() for _ in range(4)]
        if not ctypes.windll.kernel32.GetProcessTimes(
            wintypes.HANDLE(int(process._handle)), *(ctypes.byref(t) for t in times)
        ):
            raise ctypes.WinError()
    result = json.loads(output)
    cpu_ticks = sum((t.dwHighDateTime << 32) + t.dwLowDateTime for t in times[2:])
    result["process_cpu_seconds"] = cpu_ticks / 10_000_000
    samples = sorted(result["samples_us"])
    if len(samples) != trials:
        raise ValueError("The decoder did not produce all expected samples.")
    result["median_us"] = statistics.median(samples)
    result["p95_us"] = samples[math.ceil(trials * 0.95) - 1]
    result["recognition"] = [
        {"text": text, "count": count, "word_error_rate": word_error_rate(TRANSCRIPT, text)}
        for text, count in Counter(result.pop("outputs")).items()
    ]
    return result


def file_sha256(path):
    with path.open("rb") as file:
        return file_digest(file, "sha256").hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dart", type=Path, required=True, help="Path to the Dart SDK's dart.exe")
    parser.add_argument("--base", required=True, help="Git revision to compare with the workspace")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--warmups", type=int, default=3)
    parser.add_argument("--trials", type=int, default=25)
    args = parser.parse_args()
    if os.name != "nt" or args.warmups < 1 or args.trials < 1:
        parser.error("This diagnostic requires Windows and positive sample counts.")
    if args.output.exists():
        parser.error("Choose a new output file.")
    dart_exe = args.dart.resolve()
    if dart_exe.name.lower() != "dart.exe" or not dart_exe.is_file():
        parser.error("--dart must point to an installed dart.exe.")

    base = subprocess.check_output(
        ["git", "rev-parse", "--verify", "--end-of-options", f"{args.base}^{{commit}}"],
        encoding="utf-8",
    ).strip()
    base_source = subprocess.check_output(["git", "show", f"{base}:{SOURCE}"], encoding="utf-8")
    rate, decoder = extract_decoder(Path(SOURCE).read_text(encoding="utf-8"))
    if (rate, decoder) != extract_decoder(base_source) or rate != 16000:
        raise ValueError("The before and after decoder bodies must match at 16 kHz.")

    dart = subprocess.check_output([dart_exe, "--version"], text=True).strip()
    config = Path(".dart_tool/package_config.json").resolve()
    if not config.is_relative_to(Path.cwd().resolve()):
        raise ValueError("The temporary diagnostic must stay within the project directory.")
    libraries = speech_libraries(config, dart)
    models = Path("assets/offline_voice").resolve()
    manifest = json.loads((models / "manifest.json").read_text(encoding="utf-8"))
    model_hashes = {name: file_sha256(models / name) for name in MODELS}
    if any(digest != manifest["files"][name]["sha256"] for name, digest in model_hashes.items()):
        raise ValueError("The local speech model does not match the bundled model manifest.")
    with tempfile.TemporaryDirectory(prefix="momentum_speech_", dir=config.parent) as folder:
        stage = Path(folder)
        wav, pcm = stage / "synthetic.wav", stage / "synthetic.pcm"
        subprocess.run(
            ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", SYNTHESIZE],
            env={
                **os.environ,
                "MOMENTUM_PERF_VOICE": VOICE,
                "MOMENTUM_PERF_WAV": str(wav),
                "MOMENTUM_PERF_TRANSCRIPT": TRANSCRIPT,
            },
            check=True,
        )
        with wave.open(str(wav), "rb") as stream:
            if (stream.getframerate(), stream.getnchannels(), stream.getsampwidth()) != (rate, 1, 2):
                raise ValueError("Expected uncompressed 16 kHz mono PCM16.")
            audio = stream.readframes(stream.getnframes())
        pcm.write_bytes(audio)
        source, executable = stage / "decoder.dart", stage / "decoder.exe"
        source.write_text(
            f"{DART_DRIVER}\nclass OfflineVoiceService {{ static const sampleRate = {rate}; }}\n{decoder}\n",
            encoding="utf-8",
        )
        subprocess.run(
            [dart_exe, "compile", "exe", f"--packages={config}", source, "-o", executable],
            check=True,
        )
        evidence = {
            "environment": "Windows host, standalone Dart AOT PCM decoder",
            "scope": "PCM conversion and recognizer creation, decoding, and cleanup per call",
            "baseline_commit": base,
            "candidate": "workspace with matching production decoder body",
            "decoder_body_sha256": sha256(decoder.encode()).hexdigest(),
            "os": platform.platform(),
            "cpu": os.environ.get("PROCESSOR_IDENTIFIER"),
            "logical_cpus": os.cpu_count(),
            "dart": dart,
            "network": "local synthesis and local inference",
            "model": manifest["model"],
            "model_sha256": model_hashes,
            "fixture": {
                "voice": VOICE, "reference": TRANSCRIPT, "sample_rate_hz": rate,
                "wav_sha256": file_sha256(wav),
                "pcm_sha256": sha256(audio).hexdigest(),
                "duration_seconds": len(audio) / (2 * rate),
            },
            "warmups_per_run": args.warmups,
            "samples_per_run": args.trials,
            "runs": [
                decode(executable, libraries, models, pcm, args.warmups, args.trials)
                for _ in range(2)
            ],
        }
    with args.output.open("x", encoding="utf-8") as file:
        json.dump(evidence, file, indent=2)
        file.write("\n")


if __name__ == "__main__":
    main()
