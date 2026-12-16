# AGENTS.md

Guidance for coding agents working on Koensayr. Background: [`README.md`](README.md), [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md), [`docs/PATCHES.md`](docs/PATCHES.md), [`src/patches/README.md`](src/patches/README.md).

## Verification

The pinned hashes are the regression suite. Not every contributor has a Y1, so every change must be verifiable without one; test on a device too when you can.

- Byte patchers pin `STOCK_MD5`, `OUTPUT_MD5`, and `OUTPUT_DEBUG_MD5`. A change must leave the release and `--debug` outputs byte-identical for every supported firmware, unless changing them is the point; then take the new MD5s from a real run.
- `patch_y1_apk.py`: diff the patched smali for every supported firmware, release and `--debug`, before and after the change. `tools/regression.sh` pins the patched APK's content MD5s (`APK_MD5S`); update them from its output when the change is intended.
- [`tools/regression.sh`](tools/regression.sh) runs every patcher, release and `--debug`, against each supported firmware's Updater CE download. [`regression.yml`](.github/workflows/regression.yml) runs it on PRs that touch `src/patches/`.
- Smali anchors match code shape plus an expected site count. Never anchor on `.line` numbers or register numbers; they shift between firmware builds.
- Lint: `ruff check` (rules in `ruff.toml`) and `shellcheck --severity=warning` on tracked shell scripts, as [`lint.yml`](.github/workflows/lint.yml) runs them.

## Adding a firmware version

1. Add a `KNOWN_FIRMWARES` row in `apply.bash` (schema in the comment above it) and the stock music APK MD5 to `STOCK_APK_MD5S` in `patch_y1_apk.py`.
2. MD5 the new build's patch targets against each byte patcher's `STOCK_MD5`. A mismatch means the patcher needs work, not a new hash. `KNOWN_AVRCP_KL_MD5S` holds `AVRCP.kl` MD5s only.
3. Enroll each distinct image: different downloads of one version (Innioasis, Updater CE) can carry different `system.img`s. `apply.bash` prints the normalized SHA-256 it computed when no row matches.
4. Add the download to `ROMS` and its patched APK MD5s to `APK_MD5S` in `tools/regression.sh`, then run it.
5. Run `apply.bash --all` against each new download through the patch steps (it ends by flashing over MTKClient), then update the README "Stock firmware manifest" section and CHANGELOG `[Unreleased]`.

## Y1Bridge

- Runs on Android 4.2.2 (API 17, Dalvik). Java 8 source/target stays.
- AGP bundles D8, so AGP or JDK-target bumps change `classes.dex`. Keep the APK byte-identical, or check the new one against a baseline with [`tools/dalvik-smoke-test.sh`](tools/dalvik-smoke-test.sh) (Dalvik 4.2.2 under qemu) before merging.
- JDK requirements differ between the Y1Bridge build and `patch_y1_apk.py`; see [`docs/ANDROID-SDK.md`](docs/ANDROID-SDK.md#jdk-requirement).

## Docs

- Every hash, size, and offset in docs and comments comes from a command run against a real artifact, not from memory or a neighboring row.
- American English.
- CHANGELOG entries are user-facing and short; implementation detail goes in the commit message.
