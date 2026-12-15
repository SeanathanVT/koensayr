# staging/

Default location for the firmware download, staged as `rom.zip` (or `rom.rar` for Innioasis's Google Drive download). `apply.bash` checks the `system.img` inside against `KNOWN_FIRMWARES`. Drop the file here:

```bash
cp /path/to/rom.zip staging/
./apply.bash --all
```

Override with `./apply.bash --artifacts-dir <path>` to point at a different directory (e.g. on a separate drive, shared between checkouts, or kept outside the repo entirely).

The contents of this directory (other than this README) are `.gitignore`d so firmware never lands in commits. **`git clean -dfx` will nuke whatever you stage here** along with other build artifacts — keep a backup of the download if you'd rather not re-download.

See the top-level [README](../README.md) Quick start for the full flow.
