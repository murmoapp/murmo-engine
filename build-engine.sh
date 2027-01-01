#!/bin/bash
set -euo pipefail

fail() {
    printf 'Engine build: %s\n' "$*" >&2
    exit 1
}

extract_blob() {
    local size
    size=$(git -C "$upstream" cat-file -s "$1") || fail "Missing upstream object: $1"
    [[ $size -le $3 ]] || fail "Upstream file exceeds $3 bytes: ${2##*/}"
    git -C "$upstream" cat-file blob "$1" > "$2"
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
repo=https://github.com/dkaraush/tinyasr.git

cd -P -- "$(dirname -- "$0")"
mkdir -p out
work=$(mktemp -d "$PWD/out/.build.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

project="$work/project"
dependency="$project/.build/tinyasr"
upstream="$work/upstream"
mkdir -p "$dependency/src"
cp -R Cargo.toml Cargo.lock src "$project/"

git init -q --bare --object-format=sha1 "$upstream"
git -C "$upstream" remote add origin "$repo"
git -C "$upstream" config remote.origin.promisor true
git -C "$upstream" fetch --no-tags --depth=1 --filter=blob:none origin "$revision" "$pinned"
for commit in "$revision" "$pinned"; do
    [[ $(git -C "$upstream" cat-file -t "$commit") == commit ]] ||
        fail "Expected an upstream commit: $commit"
done

extract_blob "$revision:models.json" "$dependency/models.json" 1048576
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

git -C "$upstream" ls-tree -rz --full-tree "$revision" -- src/ > "$work/tree"
python3 - "$work/tree" > "$work/sources" <<'PY'
import re
import sys
from pathlib import Path

with Path(sys.argv[1]).open("rb") as tree_file:
    tree = tree_file.read(10485760 + 1)
if len(tree) > 10485760:
    sys.exit("Upstream source tree exceeds 10 MiB")

# These modules are gated out with std enabled, the C API disabled, and only the library built.
unused = {"src/ffi.rs", "src/lid/ffi.rs", "src/no_std_runtime.rs"}
seen = set()
for entry in tree.split(b"\0")[:-1]:
    metadata, path_bytes = entry.split(b"\t", 1)
    mode, kind, oid = metadata.decode("ascii").split()
    path = path_bytes.decode("utf-8", errors="surrogateescape")
    if not path.startswith("src/") or not path.endswith(".rs") or path in unused:
        continue
    if (
        kind != "blob"
        or mode not in {"100644", "100755"}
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
    extract_blob "$expected" "$destination" 10485760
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
    extract_blob "$pinned:models/$model" "$work/models/$model" 52428800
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
# Hand the same vetted tree and fixtures to the native Windows runner.
if [[ ${MURMO_WINDOWS_INPUT:-} == 1 ]]; then
    tar -C "$work" -czf out/windows-input.tar.gz project models speech.wav
fi
mv -f "$binary" out/murmo-engine
printf 'Built and tested out/murmo-engine from tinyASR %s\n' "$revision"
