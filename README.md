# Murmo engine

Standalone tinyASR worker for Murmo on Apple Silicon macOS 14+ and Windows 11 x64. The application supplies the models. The sandbox profile applies to macOS.

## Release process

Use the main branch. Store the base64 encoding of the raw 32-byte Ed25519 signing key as the Actions secret `MURMO_ENGINE_SIGNING_KEY`. Its public key must match `public-key.txt` and the key shipped with Murmo. Keep the private key outside the repository.

Run **Publish Murmo engine** manually for the first release. The scheduled job checks dkaraush/tinyasr every six hours and skips unchanged revisions. Manual runs can rebuild the same revision. Preserve workflow run numbering because clients reject older sequences.

The build job tests the worker against the bundled model catalog. A separate job signs the decoded payload bytes of `manifest.json` and publishes it alongside `murmo-engine` under the tag `engine-<run number>`. The signature authenticates the upstream commit, protocol, platform, sequence, binary size and SHA-256.

## Local build

On an Apple Silicon Mac with Command Line Tools, Git, stable Rust via rustup and Python 3, run `bash build-engine.sh <40-character-upstream-commit>`. The script uses Git to fetch the requested source revision and pinned test models and writes `out/murmo-engine`. No release key is needed for testing.

With MURMO_WINDOWS_INPUT=1 the macOS job also exports the vetted source tree, models and speech fixture. A Windows runner builds and tests that same revision. The signing job adds windows.json and murmo-engine.exe to the release. Both manifests use the same sequence and key, with distinct platform identifiers. A failure on either platform blocks publication.

To supply Windows assets for a current macOS-only engine release, dispatch **Publish Murmo engine** with **backfill_windows** enabled. This builds the revision named by the existing release, signs the Windows manifest with that release's sequence, and uploads the Windows executable before its manifest.
