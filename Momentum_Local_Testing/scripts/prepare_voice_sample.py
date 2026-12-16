import hashlib
import json
import sys
import tarfile
import wave
from pathlib import Path


def main():
    root = Path(__file__).resolve().parents[1]
    clone = root / "workspace" / "momentum"
    archive = Path(sys.argv[1])
    manifest = json.loads((clone / "assets" / "offline_voice" / "manifest.json").read_bytes())
    with archive.open("rb") as handle:
        digest = hashlib.file_digest(handle, "sha256").hexdigest()
    if digest != manifest["archive_sha256"]:
        raise SystemExit("Voice model archive failed the pinned SHA-256 check")
    target = clone / ".dart_tool" / "voice_model" / "sample.pcm"
    if not target.resolve().is_relative_to(root):
        raise SystemExit("Sample output must remain within the QA folder")
    target.parent.mkdir(parents=True, exist_ok=True)
    with tarfile.open(archive, "r:bz2") as bundle:
        for member in bundle:
            if not member.isfile() or not member.name.endswith("/test_wavs/0.wav"):
                continue
            with bundle.extractfile(member) as audio, wave.open(audio, "rb") as sample:
                if (sample.getframerate(), sample.getnchannels(), sample.getsampwidth()) != (16000, 1, 2):
                    raise SystemExit("Unexpected test waveform format")
                pcm = sample.readframes(sample.getnframes())
            if target.exists():
                if target.read_bytes() != pcm:
                    raise SystemExit("Existing QA audio sample differs from the pinned example")
            else:
                with target.open("xb") as output:
                    output.write(pcm)
            print(f"Verified model-archive example ({len(pcm)} bytes of local PCM)")
            return
    raise SystemExit("The reference waveform is missing from the archive")


if __name__ == "__main__":
    main()
