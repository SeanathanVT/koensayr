#!/usr/bin/env bash
#
# dalvik-smoke-test.sh — install two Y1Bridge APKs on Android-x86 4.2.2
# (API 17, Dalvik) under qemu and compare how they verify and behave.
# Prereqs: qemu-system-i386, xorriso, curl, python3, sha256sum, the
# Android SDK (tools/install-android-sdk.sh).

set -euo pipefail

case "${1:-}" in
    -h|--help|"")
        cat <<EOF
Usage: ./tools/dalvik-smoke-test.sh <baseline.apk> <candidate.apk>

Checks a Y1Bridge build on the same Android release and Dalvik VM the Y1
runs, without a device. For each APK it:
  1. installs it (Dalvik verifies every class at install time),
  2. starts MediaBridgeService through BootReceiver,
  3. binds the way MtkBt does and calls every Binder transaction code
     against a paused and a playing y1-track-info fixture,
  4. checks the y1-papp-set write.

PASS needs no Dalvik verifier (VFY) messages, a clean start, and replies
identical to the baseline. The one exception is position() while playing,
which is time-based by design.

Typical use: build the baseline from main and the candidate from your
branch (src/Y1Bridge/app/build/outputs/apk/debug/app-debug.apk), copying
each out before building the other.

Android-x86 on qemu is x86: verification and interpreter behavior match
the Y1, the ARM JIT does not.

Guest image: Android-x86 4.2-20130228 (Android 4.2.2), from an archive.org
mirror, pinned by SHA-256. Cached in tools/dalvik-smoke-test/cache/.

Disk:    ~250 MB
Network: ~200 MB (skipped on cache hit)
Time:    ~1 minute per run (TCG emulation), plus the first download
Prereq:  qemu-system-i386 (dnf install qemu-system-x86-core,
         apt install qemu-system-x86), xorriso, curl, python3, sha256sum
EOF
        [[ -n "${1:-}" ]] && exit 0 || exit 2
        ;;
esac

[[ $# -eq 2 ]] || { echo "ERROR: expected <baseline.apk> <candidate.apk>; see --help" >&2; exit 2; }

ISO_NAME="android-x86-4.2-20130228.iso"
ISO_URL="https://archive.org/download/sjarb_android_20130228/${ISO_NAME}"
ISO_SHA256="fe91eb4e62a4ebe3983de48e431536e79ce39ae2c2200e6647bf89a1d2a8917b"
# Give up after IDLE_TIMEOUT s without new console output, or TOTAL_TIMEOUT s overall.
IDLE_TIMEOUT=180
TOTAL_TIMEOUT=900

for f in "$1" "$2"; do
    [[ -f "$f" ]] || { echo "ERROR: ${f} not found" >&2; exit 2; }
done
APK_A=$(realpath "$1")
APK_B=$(realpath "$2")

cd "$(dirname "${BASH_SOURCE[0]}")"
TOOLS_DIR="$(pwd)"
REPO_ROOT="$(cd .. && pwd)"
SMOKE_DIR="${TOOLS_DIR}/dalvik-smoke-test"
CACHE="${SMOKE_DIR}/cache"
RUN="${CACHE}/run"

missing=()
for c in qemu-system-i386 xorriso curl python3 sha256sum; do
    command -v "$c" >/dev/null 2>&1 || missing+=("$c")
done
if (( ${#missing[@]} )); then
    echo "ERROR: missing: ${missing[*]} (see --help for install hints)" >&2
    exit 1
fi

if [[ -z "${ANDROID_HOME:-}" && -f "${REPO_ROOT}/src/Y1Bridge/local.properties" ]]; then
    ANDROID_HOME=$(sed -n 's/^sdk\.dir=//p' "${REPO_ROOT}/src/Y1Bridge/local.properties")
    export ANDROID_HOME
fi
[[ -n "${ANDROID_HOME:-}" ]] || { echo "ERROR: Android SDK not found; run tools/install-android-sdk.sh" >&2; exit 1; }

mkdir -p "$CACHE"
iso="${CACHE}/${ISO_NAME}"
if [[ ! -f "$iso" ]] || [[ $(sha256sum "$iso" | awk '{print $1}') != "$ISO_SHA256" ]]; then
    echo "Downloading ${ISO_NAME}.."
    curl -fL --retry 3 --progress-bar -o "${iso}.part" "$ISO_URL"
    if [[ $(sha256sum "${iso}.part" | awk '{print $1}') != "$ISO_SHA256" ]]; then
        rm -f "${iso}.part"
        echo "ERROR: ${ISO_NAME} SHA-256 mismatch" >&2
        exit 1
    fi
    mv "${iso}.part" "$iso"
fi

rm -rf "$RUN"
mkdir -p "${RUN}/payload"
xorriso -osirrox on -indev "$iso" -extract /kernel "${RUN}/kernel" -extract /initrd.img "${RUN}/initrd.img" >/dev/null 2>&1

echo "Building probe APK.."
"${REPO_ROOT}/src/Y1Bridge/gradlew" -q -p "${SMOKE_DIR}/probe" assembleDebug
cp "${SMOKE_DIR}/probe/build/outputs/apk/debug/y1bridge-probe-debug.apk" "${RUN}/payload/probe.apk"
cp "$APK_A" "${RUN}/payload/a.apk"
cp "$APK_B" "${RUN}/payload/b.apk"

# y1-track-info fixtures (layout: MediaBridgeService.java). Slot 1 is active
# and slot 0 holds decoy strings, so a wrong slot offset shows in the replies.
python3 -I - "${RUN}/payload" <<'EOF'
import struct, sys
def slot(status, title):
    s = bytearray(1104)
    struct.pack_into('>Q', s, 0, 0x0102030405060708)
    for off, txt in ((8, title), (264, 'Ärtist ✓'), (520, 'Albüm 東京')):
        b = txt.encode()
        s[off:off + len(b)] = b
    struct.pack_into('>I', s, 776, 245000)
    struct.pack_into('>I', s, 780, 61000)
    s[792] = status
    s[795] = 2
    s[796] = 1
    return s
for name, status in (('track-paused', 2), ('track-playing', 1)):
    f = bytearray(2213)
    f[0] = 1
    f[4:1108] = slot(0, 'WRONG SLOT')
    f[1108:2212] = slot(status, 'Tëst Title ✓')
    open(f'{sys.argv[1]}/{name}', 'wb').write(f)
EOF

cat > "${RUN}/payload/run.sh" <<'EOF'
T=$1
F=/data/data/com.innioasis.y1/files
echo "SMOKE step boot-wait"
until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 2; done
echo "SMOKE build $(getprop ro.build.version.release) sdk=$(getprop ro.build.version.sdk)"
mkdir -p $F
chmod 771 /data/data/com.innioasis.y1
chmod 777 $F
# install_apk <apk>: pm install with a 90 s watchdog. On a stall, dump the
# package manager's state and end the run so the host reports it right away.
install_apk() {
    pm install "$1" >/dev/null 2>&1 &
    p=$!
    i=0
    while kill -0 $p 2>/dev/null; do
        if [ $i -ge 90 ]; then
            echo "SMOKE diag pm install $1 still running after 90 s"
            logcat -d -v brief | tail -n 40 | sed 's/^/SMOKE diag /'
            ps | grep -E 'installd|dexopt|system_server|defcontainer| pm$|app_process' | sed 's/^/SMOKE diag ps /'
            echo "SMOKE end"
            exit 1
        fi
        sleep 1
        i=$((i+1))
    done
}
echo "SMOKE step install probe"
install_apk $T/probe.apk
wait_log() {
    i=0
    until logcat -d -v raw -s "$1" | grep -q "$2" || [ $i -ge 120 ]; do sleep 1; i=$((i+1)); done
}
probe() {
    logcat -c
    am startservice -n com.koensayr.y1.probe/.Probe >/dev/null
    wait_log Y1Probe:I '^done$'
    logcat -d -v raw -s Y1Probe:I | grep -v '^--------- beginning of' | sed "s/^/SMOKE $1 $2 /"
}
for v in a b; do
    rm -f $F/y1-papp-set
    cat $T/track-paused > $F/y1-track-info
    chmod 644 $F/y1-track-info
    logcat -c
    echo "SMOKE step install $v"
    install_apk $T/$v.apk
    logcat -d | grep -E 'VFY|dexopt' | sed "s/^/SMOKE $v install /"
    logcat -c
    am broadcast -a android.intent.action.BOOT_COMPLETED -n com.koensayr.y1.bridge/.BootReceiver >/dev/null
    wait_log Y1Bridge:D onCreate
    logcat -d | grep -E 'Y1Bridge|AndroidRuntime.*FATAL|VFY' | sed "s/^/SMOKE $v start /"
    echo "SMOKE step probe $v paused"
    probe $v paused
    echo "SMOKE $v papp $(busybox hexdump -e '2/1 "%02x"' $F/y1-papp-set 2>/dev/null)"
    cat $T/track-playing > $F/y1-track-info
    echo "SMOKE step probe $v playing"
    probe $v playing
    pm uninstall com.koensayr.y1.bridge >/dev/null
done
echo "SMOKE end"
EOF

xorriso -as mkisofs -quiet -R -J -o "${RUN}/payload.iso" "${RUN}/payload" 2>/dev/null

echo "Booting Android-x86 4.2.2 (serial log: ${RUN}/console.log).."
mkfifo "${RUN}/console.in"
# No guest network: with one, the first pm install never returns.
qemu-system-i386 -accel tcg -m 1024 -nic none -display none -vga std -no-reboot \
    -kernel "${RUN}/kernel" -initrd "${RUN}/initrd.img" \
    -append "root=/dev/ram0 androidboot.hardware=android_x86 console=ttyS0,115200 quiet SRC= DATA=" \
    -drive "file=${iso},media=cdrom,index=0,readonly=on" \
    -drive "file=${RUN}/payload.iso,media=cdrom,index=1,readonly=on" \
    -serial stdio -monitor none <"${RUN}/console.in" >"${RUN}/console.log" 2>&1 &
qemu_pid=$!
exec 3>"${RUN}/console.in"
trap 'kill "$qemu_pid" 2>/dev/null || true' EXIT

console_tail() { echo "--- last 40 console lines ---" >&2; tr -d '\r' <"${RUN}/console.log" | tail -n 40 >&2; }

# wait_for <regex>: poll the serial log until a line matches. Fails when the
# log stops growing for IDLE_TIMEOUT s or the run passes TOTAL_TIMEOUT s.
started=$SECONDS
wait_for() {
    local size=-1 grown=$SECONDS cur
    until tr -d '\r' <"${RUN}/console.log" | grep -qE "$1"; do
        kill -0 "$qemu_pid" 2>/dev/null || { echo "ERROR: qemu exited; see ${RUN}/console.log" >&2; console_tail; exit 1; }
        cur=$(wc -c <"${RUN}/console.log")
        (( cur == size )) || { size=$cur; grown=$SECONDS; }
        if (( SECONDS - grown >= IDLE_TIMEOUT || SECONDS - started >= TOTAL_TIMEOUT )); then
            echo "ERROR: timed out waiting for '$1'; see ${RUN}/console.log" >&2
            console_tail
            exit 1
        fi
        sleep 2
    done
}

wait_for 'root@x86'
echo 'mkdir -p /data/t && mount -t iso9660 -o ro /dev/block/sr1 /data/t && sh /data/t/run.sh /data/t' >&3
echo "Running tests in the guest.."
wait_for '^SMOKE end'

tr -d '\r' <"${RUN}/console.log" | grep '^SMOKE ' >"${RUN}/results.txt"
grep "^SMOKE build" "${RUN}/results.txt" | cut -d" " -f2-

fail=0
check() { if eval "$2"; then echo "  ok   $1"; else echo "  FAIL $1"; fail=1; fi; }
replies() { sed -n "s/^SMOKE $1 $2 //p" "${RUN}/results.txt"; }
for v in a b; do
    [[ $v == a ]] && echo "baseline: $1" || echo "candidate: $2"
    check "dexopt ran"                 "grep -q '^SMOKE $v install .*dexopt' '${RUN}/results.txt'"
    check "no Dalvik verifier messages" "! grep -qE '^SMOKE $v (install|start) .*VFY' '${RUN}/results.txt'"
    check "service started"            "grep -q '^SMOKE $v start .*MediaBridgeService.onCreate' '${RUN}/results.txt'"
    check "no crash"                   "! grep -q '^SMOKE $v start .*FATAL' '${RUN}/results.txt'"
    check "all transactions answered"  "[[ \$(replies $v paused | grep -c handled=true) -eq 39 && \$(replies $v playing | grep -c handled=true) -eq 39 ]]"
    check "papp-set written (02 03)"   "grep -q '^SMOKE $v papp 0203$' '${RUN}/results.txt'"
done
echo "candidate vs baseline:"
check "paused replies identical"   "diff <(replies a paused) <(replies b paused) >&2"
check "playing replies identical (except position)" \
    "diff <(replies a playing | grep -v '^code=25 ') <(replies b playing | grep -v '^code=25 ') >&2"

if (( fail )); then
    echo "FAIL (details: ${RUN}/results.txt)"
    exit 1
fi
echo "PASS"
