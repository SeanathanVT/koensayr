#!/usr/bin/env bash
#
# regression.sh — run every patcher, release and --debug, against each
# enrolled stock firmware and check the outputs against their pinned MD5s.
# Prereqs: curl, unzip, debugfs (e2fsprogs), sha256sum, python3 with
# androguard (tools/setup.sh), Java 11-21.

set -euo pipefail

case "${1:-}" in
    -h|--help)
        cat <<EOF
Usage: ./tools/regression.sh

For each stock firmware below it downloads the Updater CE rom.zip, pulls
the patch targets out of system.img with debugfs (no mount, no sudo), and
runs every patcher with and without KOENSAYR_DEBUG=1. The byte patchers
check their own output MD5s; the music APK's patched smali is checked
against APK_MD5S in this script. Prints PASS or a list of failures and exits non-zero.

Firmware: y1-community/y1-stock-rom releases 3.0.2, 3.0.7, 3.1.2, pinned
by SHA-256. Cached in tools/regression-cache/.

Disk:    ~1.6 GB
Network: ~760 MB (skipped on cache hit)
Time:    ~5 minutes, plus the first download
EOF
        exit 0
        ;;
    "") ;;
    *) echo "ERROR: unexpected argument ${1}; see --help" >&2; exit 2 ;;
esac

ROM_URL="https://github.com/y1-community/y1-stock-rom/releases/download"
# <version>|<rom.zip SHA-256>
ROMS=(
    "3.0.2|7ee9aa5bf1c134f71e1f41d92cb90975f2225f9ad9db9617b392ddf653f764b1"
    "3.0.7|7cbffcbe7dc1beb823e9ab8d37cea6120d16856bba49e02ed2d6e1548832e695"
    "3.1.2|4a9a7719024b953e64bb35c21052628e35558cadb163416846e007ce65e40dfc"
)

# <path under /system>|<patcher>
BYTE_PATCHES=(
    "app/MtkBt.odex|patch_mtkbt_odex.py"
    "bin/mtkbt|patch_mtkbt.py"
    "lib/libextavrcp_jni.so|patch_libextavrcp_jni.py"
    "lib/libextavrcp.so|patch_libextavrcp.py"
    "lib/libaudio.a2dp.default.so|patch_libaudio_a2dp.py"
    "usr/keylayout/AVRCP.kl|patch_avrcp_kl.py"
)

# MD5 over the patched smali tree (sorted paths + contents), not the APK:
# apktool orders DEX classes by directory listing order, which differs per
# filesystem, and the zip bytes depend on the host's zlib.
# <version>|<release MD5>|<debug MD5>
APK_MD5S=(
    "3.0.2|1b03bbf902af2d157ca5023a8a5fc177|133792ef3ba4b9cee40df1316e6d49ab"
    "3.0.7|7ffb71b74a7ae43652a5565d67a6322a|c07ec6e39efc5b8c534cab68b6d4b5c3"
    "3.1.2|6418005e4cf8dcd1f8ed9299b3c32087|d6f3c2927dd3d0bba60873b612ff686f"
)

cd "$(dirname "${BASH_SOURCE[0]}")"
TOOLS_DIR="$(pwd)"
PATCHES_DIR="$(cd ../src/patches && pwd)"
CACHE="${TOOLS_DIR}/regression-cache"
RUN="${CACHE}/run"

missing=()
for c in curl unzip debugfs sha256sum python3 java; do
    command -v "$c" >/dev/null 2>&1 || missing+=("$c")
done
if (( ${#missing[@]} )); then
    echo "ERROR: missing: ${missing[*]}" >&2
    exit 1
fi
PYTHON=python3
[[ -x "${TOOLS_DIR}/python-venv/bin/python3" ]] && PYTHON="${TOOLS_DIR}/python-venv/bin/python3"

rm -rf "$RUN"
mkdir -p "$RUN"
failures=()

for row in "${ROMS[@]}"; do
    IFS='|' read -r ver sha <<<"$row"
    zip="${CACHE}/${ver}.zip"
    if [[ ! -f "$zip" ]] || [[ $(sha256sum "$zip" | awk '{print $1}') != "$sha" ]]; then
        echo "Downloading ${ver} rom.zip.."
        curl -fL --retry 3 --progress-bar -o "${zip}.part" "${ROM_URL}/${ver}/rom.zip"
        if [[ $(sha256sum "${zip}.part" | awk '{print $1}') != "$sha" ]]; then
            echo "ERROR: ${ver} rom.zip SHA-256 mismatch" >&2
            exit 1
        fi
        mv "${zip}.part" "$zip"
    fi

    stock="${RUN}/${ver}/stock"
    mkdir -p "$stock"
    img="${RUN}/system.img"
    unzip -p "$zip" "$(unzip -Z1 "$zip" | awk -F/ '$NF == "system.img"')" >"$img"
    apk_rel="app/com.innioasis.y1_${ver}.apk"
    for rel in "${BYTE_PATCHES[@]%%|*}" "$apk_rel"; do
        debugfs -R "dump /${rel} ${stock}/${rel##*/}" "$img" 2>/dev/null
        [[ -s "${stock}/${rel##*/}" ]] || { echo "ERROR: /${rel} not found in ${ver} system.img" >&2; exit 1; }
    done
    rm -f "$img"

    IFS='|' read -r _ apk_release apk_debug < <(printf '%s\n' "${APK_MD5S[@]}" | grep "^${ver}|")
    for mode in release debug; do
        out="${RUN}/${ver}/${mode}"
        mkdir -p "$out"
        debug=""; [[ "$mode" == debug ]] && debug=1
        echo "== ${ver} ${mode}"

        for p in "${BYTE_PATCHES[@]}"; do
            script="${p##*|}" name="${p%%|*}"; name="${name##*/}"
            log="${out}/${name}.log"
            if KOENSAYR_DEBUG="$debug" "$PYTHON" "${PATCHES_DIR}/${script}" "${stock}/${name}" \
                    --output "${out}/${name}" >"$log" 2>&1; then
                echo "  ok    ${name}"
            else
                echo "  FAIL  ${name}"; tail -n 20 "$log" | sed 's/^/        /'
                failures+=("${ver} ${mode} ${name}")
            fi
        done

        want="$apk_release"; [[ "$mode" == debug ]] && want="$apk_debug"
        log="${out}/music-apk.log"
        if (cd "$out" && KOENSAYR_DEBUG="$debug" "$PYTHON" "${PATCHES_DIR}/patch_y1_apk.py" \
                --clean-staging "${stock}/${apk_rel##*/}" >"$log" 2>&1); then
            got=$("$PYTHON" -c 'import glob, hashlib, sys
h = hashlib.md5()
for f in sorted(glob.glob("smali*/**/*.smali", root_dir=sys.argv[1], recursive=True)):
    h.update(f.encode() + b"\0" + open(f"{sys.argv[1]}/{f}", "rb").read())
print(h.hexdigest())' "${TOOLS_DIR}/../staging/y1-apk/unpacked")
            if [[ "$got" == "$want" ]]; then
                echo "  ok    music APK"
            else
                echo "  FAIL  music APK smali md5 ${got}, expected ${want}"
                failures+=("${ver} ${mode} music APK")
            fi
        else
            echo "  FAIL  music APK"; tail -n 20 "$log" | sed 's/^/        /'
            failures+=("${ver} ${mode} music APK")
        fi
    done
done

if (( ${#failures[@]} )); then
    echo "FAIL:"; printf '  %s\n' "${failures[@]}"
    exit 1
fi
echo "PASS"
