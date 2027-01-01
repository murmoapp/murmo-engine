import json
import re
import struct
import subprocess
import sys
from pathlib import Path


def read_pcm(wav):
    if wav[:4] != b"RIFF" or wav[8:12] != b"WAVE":
        raise ValueError("Expected RIFF/WAVE from afconvert")
    offset = 12
    while offset + 8 <= len(wav):
        chunk, length = struct.unpack_from("<4sI", wav, offset)
        start = offset + 8
        end = start + length
        if chunk == b"data" and end <= len(wav) and length > 0 and length % 4 == 0:
            return wav[start:end]
        offset = end + length % 2
    raise ValueError("Missing or incomplete WAVE audio")


binary, models, wave_path = sys.argv[1:]
pcm = read_pcm(Path(wave_path).read_bytes())


def run_worker(languages, audio):
    config = json.dumps({
        "folder": models,
        "extra": "",
        "languages": languages,
        "fillers": False,
        "rules": [],
    }).encode()
    return subprocess.run(
        [binary], input=config + b"\n" + audio, capture_output=True, timeout=120
    )


for languages in (["en"], ["sl", "en"]):
    result = run_worker(languages, pcm)
    text = result.stdout.decode("utf-8")
    words = set(re.findall(r"[a-z]+", text.lower()))
    expected = {"hello", "world", "test", "speech", "recognition"}
    if result.returncode or len(expected & words) < 4:
        sys.exit(f"{languages}: {result.stderr.decode()}\nUnexpected transcript: {text!r}")
    print(f"{languages}: {text}")

# Exercise the other bundled ASR model with silence, independent of installed voices.
result = run_worker(["sl"], bytes(16_000 * 4))
if result.returncode or result.stdout:
    sys.exit(f"Slovenian silence failed: {result.stderr!r}, {result.stdout!r}")

result = run_worker(["en"], pcm + b"\x00")
if not result.returncode or result.stdout or b"Incomplete audio sample" not in result.stderr:
    sys.exit(f"Incomplete sample was not rejected: {result.stderr!r}, {result.stdout!r}")
