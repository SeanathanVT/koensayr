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
check their own output MD5s; the music APK's contents are checked against
APK_MD5S in this script. Prints PASS or a list of failures and exits non-zero.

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

# MD5 over each entry's name and uncompressed data, not the zip file: the
# zip bytes depend on the host's zlib (zlib-ng deflates differently).
# Pinned here, not in patch_y1_apk.py, since apktool also runs on the host JDK.
# <version>|<release MD5>|<debug MD5>
APK_MD5S=(
    "3.0.2|75ad04ee543e057b11dd07b94f86fdcd|a9846a47240344551f49d4c5cd8e4e9e"
    "3.0.7|2b9195cb3c4cd5f0d7a65021af290912|e018ffc042761c59f9e06e961989a956"
    "3.1.2|ded38c9572f849bfc855c658b449a48e|11572356922259f66dc02733001c238c"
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
            got=$("$PYTHON" -c 'import hashlib, sys, zipfile
z = zipfile.ZipFile(sys.argv[1]); h = hashlib.md5()
for i in z.infolist(): h.update(i.filename.encode() + b"\0" + z.read(i))
print(h.hexdigest())' "${out}/output/com.innioasis.y1_${ver}-patched.apk")
            if [[ "$got" == "$want" ]]; then
                echo "  ok    music APK"
            else
                echo "  FAIL  music APK content md5 ${got}, expected ${want}"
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
