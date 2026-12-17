"""Prepare bundled offline ASR assets at development time; never called by the app."""
import hashlib
import json
import errno
from pathlib import Path
import shutil
import sys
import tarfile
import tempfile
import urllib.error
import urllib.request
import wave

ROOT = Path(__file__).resolve().parents[1]
DEST = ROOT / 'assets' / 'offline_voice'
CACHE = ROOT / '.dart_tool' / 'voice_model'
URL = ('https://github.com/k2-fsa/sherpa-onnx/releases/download/'
       'asr-models/sherpa-onnx-whisper-base.tar.bz2')
FILES = {
    'base-encoder.int8.onnx': 'encoder.int8.onnx',
    'base-decoder.int8.onnx': 'decoder.int8.onnx',
    'base-tokens.txt': 'tokens.txt',
}


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def main():
    DEST.mkdir(parents=True, exist_ok=True)
    CACHE.mkdir(parents=True, exist_ok=True)
    archive = CACHE / 'whisper-base.tar.bz2'
    manifest_path = DEST / 'manifest.json'
    if not manifest_path.is_file():
        raise ValueError('The tracked model manifest is required.')
    expected = json.loads(manifest_path.read_text(encoding='utf-8'))
    if not archive.exists() or sha256(archive) != expected['archive_sha256']:
        print('Downloading multilingual model for bundling (~208 MB).', flush=True)
        with tempfile.TemporaryDirectory(dir=CACHE) as staging:
            partial = Path(staging) / archive.name
            # URL is a fixed HTTPS publisher release and the download is pinned below.
            with urllib.request.urlopen(URL, timeout=120) as source, partial.open('wb') as target:  # nosec B310
                shutil.copyfileobj(source, target)
            if sha256(partial) != expected['archive_sha256']:
                raise ValueError('The downloaded model failed verification. Try again later.')
            partial.replace(archive)
    archive_hash = sha256(archive)
    with tempfile.TemporaryDirectory(dir=DEST) as staging:
        unpack(archive, Path(staging), expected, archive_hash)


def unpack(archive, staging, expected, archive_hash):
    found = {}
    with tarfile.open(archive, 'r:bz2') as bundle:
        # Extract only named regular files; never trust archive paths or links.
        for member in bundle:
            name = Path(member.name).name
            if member.isfile() and member.name.endswith('/test_wavs/0.wav'):
                sample = CACHE / 'sample.wav'
                sample.write_bytes(bundle.extractfile(member).read())
                with wave.open(str(sample), 'rb') as wav:
                    if wav.getframerate() != 16000 or wav.getnchannels() != 1 or wav.getsampwidth() != 2:
                        raise RuntimeError('Unexpected test waveform format')
                    (CACHE / 'sample.pcm').write_bytes(wav.readframes(wav.getnframes()))
            if name not in FILES or not member.isfile():
                continue
            target = staging / FILES[name]
            with bundle.extractfile(member) as source, target.open('wb') as output:
                shutil.copyfileobj(source, output)
            found[target.name] = {'bytes': target.stat().st_size, 'sha256': sha256(target)}
    if set(found) != set(FILES.values()):
        raise ValueError('The model archive is incomplete.')
    if expected['files'] != found:
        raise ValueError('The model files did not match the pinned checksums.')
    manifest = staging / 'manifest.json'
    manifest.write_text(json.dumps({
        'model': 'multilingual-whisper-base-int8', 'source': URL,
        'archive_sha256': archive_hash, 'files': found,
    }, indent=2) + '\n')
    for name in found:
        (staging / name).replace(DEST / name)
    manifest.replace(DEST / manifest.name)
    print(f'Offline model ready: {sum(f["bytes"] for f in found.values()) / 1048576:.1f} MiB', flush=True)


if __name__ == '__main__':
    try:
        main()
    except (urllib.error.URLError, TimeoutError):
        sys.exit('Offline voice download failed. Check your connection and rerun this command.')
    except OSError as error:
        if error.errno in (errno.ENOSPC, errno.EDQUOT) or getattr(error, 'winerror', None) in (39, 112):
            sys.exit('Device storage is full. Free space for the archive and model files, then rerun.')
        sys.exit('Offline voice files could not be written. Check access to the checkout and rerun.')
    except (ValueError, KeyError, RuntimeError, tarfile.TarError):
        sys.exit('Offline voice assets failed verification. Restore the tracked manifest, check the model cache, and rerun.')
