#!/bin/bash
set -euo pipefail

fail() {
    printf 'Engine build: %s\n' "$*" >&2
    exit 1
}

fetch() {
    curl -q --fail --silent --show-error --proto '=https' \
        --retry 3 --connect-timeout 15 --max-time 180 --max-filesize "$3" \
        --output "$2" "$1"
}

verify_sha256() {
    local actual
    actual=$(shasum -a 256 < "$1")
    [[ ${actual%% *} == "$2" ]] || fail "SHA-256 mismatch for ${1##*/}"
}

[[ $# == 1 && $1 =~ ^[0-9a-fA-F]{40}$ ]] || fail 'Usage: bash build-engine.sh <upstream 40-hex commit SHA>'
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || fail 'Run this build on Apple Silicon macOS.'
revision=$(printf '%s' "$1" | tr 'A-F' 'a-f')
pinned=caecfc07cc1ebc5cc13337642ae7641c56455a6d
catalog_hash=2cf080fdd6d423e5cdc5157011698ef38c91cb3d7e2e538a9ed0c042746828af
repo=dkaraush/tinyasr
raw="https://raw.githubusercontent.com/$repo"

cd -P -- "$(dirname -- "$0")"
mkdir -p out
work=$(mktemp -d "$PWD/out/.build.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

project="$work/project"
dependency="$project/.build/tinyasr"
mkdir -p "$dependency/src"
cp -R Cargo.toml Cargo.lock src "$project/"

fetch "$raw/$revision/models.json" "$dependency/models.json" 1048576
verify_sha256 "$dependency/models.json" "$catalog_hash"

# The trusted manifest keeps upstream build scripts and dependency changes out of the build.
cat > "$dependency/Cargo.toml" <<'MANIFEST'
[package]
name = "tinyasr"
version = "0.1.0"
edition = "2024"
autobins = false
build = false

[features]
default = ["std"]
std = []
c-api = []
MANIFEST

fetch "https://api.github.com/repos/$repo/git/trees/$revision?recursive=1" "$work/tree.json" 10485760
python3 - "$work/tree.json" > "$work/sources" <<'PY'
import json
import re
import sys
from pathlib import Path

tree = json.loads(Path(sys.argv[1]).read_bytes())
if tree["truncated"] is not False:
    sys.exit("Incomplete upstream source tree")

# These modules are gated out with std enabled, the C API disabled, and only the library built.
unused = {"src/ffi.rs", "src/lid/ffi.rs", "src/no_std_runtime.rs"}
seen = set()
for entry in tree["tree"]:
    path = entry["path"]
    if not path.startswith("src/") or not path.endswith(".rs") or path in unused:
        continue
    oid = entry["sha"]
    if (
        entry["type"] != "blob"
        or entry["mode"] not in {"100644", "100755"}
        or not re.fullmatch(r"src/(?:[A-Za-z0-9_][A-Za-z0-9_-]*/)*[A-Za-z0-9_][A-Za-z0-9_-]*\.rs", path)
        or not re.fullmatch(r"[a-f0-9]{40}", oid)
        or path.lower() in seen
    ):
        sys.exit(f"Invalid upstream Rust file entry: {path!r}")
    seen.add(path.lower())
    print(oid, path)

if "src/lib.rs" not in seen:
    sys.exit("Missing upstream Rust library")
PY

while read -r expected path; do
    destination="$dependency/$path"
    mkdir -p "${destination%/*}"
    fetch "$raw/$revision/$path" "$destination" 10485760
    actual=$(GIT_DIR="$work/no-git" git hash-object --no-filters --stdin < "$destination")
    [[ $actual == "$expected" ]] || fail "Blob hash mismatch for $path"
done < "$work/sources"

target=aarch64-apple-darwin
(
    cd "$project"
    # Apply the deployment target to the executable link, keeping host proc macros at Rust's baseline.
    env -u MACOSX_DEPLOYMENT_TARGET cargo +stable rustc --locked --release \
        --bin murmo-engine --target "$target" --target-dir "$work/target" \
        -- -C link-arg=--target=arm64-apple-macos14.0
)

binary="$work/target/$target/release/murmo-engine"
[[ $(lipo -archs "$binary") == arm64 ]] || fail 'Expected an arm64 executable.'
xcrun vtool -show-build "$binary" |
    awk '$1 == "platform" && $2 == "MACOS" { macos = 1 }
         $1 == "minos" && $2 == "14.0" { minimum = 1 }
         END { exit !(macos && minimum) }' || fail 'Expected a macOS 14.0 deployment target.'
codesign --force --sign - --timestamp=none "$binary"
codesign --verify --strict "$binary"

# Test with the models already deployed by the app.
mkdir "$work/models"
while read -r expected model; do
    fetch "$raw/$pinned/models/$model" "$work/models/$model" 52428800
    verify_sha256 "$work/models/$model" "$expected"
done <<'MODELS'
633afa5ce0d5f8395bf340c40d74135e8c688e9039d7a29b2f3793ceb1fe55a9  bg-sr-hr-bs-sl-mk.tzf.gz
5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53  en-ru-uk.tzf.gz
4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13  silero_vad.onnx.gz
3c5a84e8ef21c8245f07a9fe1f3ea2c0bf1366b2a2db7ecc26668d491ecf8e79  tinylid.bin.gz
MODELS

phrase='Hello world. This is a simple test of speech recognition on my computer.'
if ! /usr/bin/say -v Samantha -o "$work/speech.aiff" "$phrase" || [[ ! -s "$work/speech.aiff" ]]; then
    /usr/bin/say -o "$work/speech.aiff" "$phrase"
fi
/usr/bin/afconvert -f WAVE -d LEF32@16000 -c 1 "$work/speech.aiff" "$work/speech.wav"
python3 tests/smoke.py "$binary" "$work/models" "$work/speech.wav"
mv -f "$binary" out/murmo-engine
printf 'Built and tested out/murmo-engine from tinyASR %s\n' "$revision"
