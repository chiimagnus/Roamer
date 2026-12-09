#!/bin/bash
# Issue 26 P0 experiment. Use only a dedicated, booted test Simulator.
set -euo pipefail
if [ "$#" -ne 2 ]; then
    echo "Usage: bash Tests/AutomationProbe/verify.sh <HappyPianist checkout> <test device UDID>" >&2
    exit 2
fi
checkout="$(cd "$1" && pwd)"
device="$2"
cd "$(dirname "$0")/../.."
root="$PWD"
commit=35815560ef2db97b65f751aa6b7a0e92d601fc65
mkdir -p .build/acceptance
out="$(mktemp -d "$root/.build/acceptance/automation-probe.XXXXXXXX")"
snapshot="$out/HappyPianist"
mkdir "$snapshot"
echo "Evidence: $out"
git -C "$checkout" archive "$commit" | tar -x -C "$snapshot"
# The private score directory is ignored in the consumer checkout.
mkdir -p "$snapshot/Resources/SeedScores"
patch -d "$snapshot" -p1 < Tests/AutomationProbe/HappyPianist.patch
cp Sources/RoamerProbeWire/ProbeWire.swift "$snapshot/HappyPianistAVPUITests/ProbeWire.swift"

swift build --product roamer-camera-probe > "$out/host-build.log" 2>&1
common=(
    -project "$snapshot/HappyPianist.xcodeproj"
    -scheme HappyPianistAVPUITests
    -configuration Debug
    -destination "platform=visionOS Simulator,id=$device"
    -destination-timeout 60
    -derivedDataPath "$out/derived"
    -parallel-testing-enabled NO
    -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates
    CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
)
xcodebuild "${common[@]}" -jobs 2 build-for-testing > "$out/guest-build.log" 2>&1

session="$(mktemp -d /tmp/roamer-probe.XXXXXXXX)"
host_pid=""
cleanup() {
    if [ -n "$host_pid" ] && kill -0 "$host_pid" 2>/dev/null; then
        # The finite host normally observes the peer disconnect and recovers.
        # Do not terminate a live host while it may still own the camera.
        wait "$host_pid" || true
    fi
    rmdir "$session" 2>/dev/null || true
}
trap cleanup EXIT
umask 077
.build/debug/roamer-camera-probe "$device" "$session/control.sock" com.chiimagnus.HappyPianistAVP > "$out/host-run.log" 2>&1 &
host_pid=$!
for ((i=0; i<200; i++)); do
    [ -S "$session/control.sock" ] && break
    kill -0 "$host_pid" 2>/dev/null || { cat "$out/host-run.log"; exit 1; }
    sleep .1
done
test -S "$session/control.sock"
set +e
TEST_RUNNER_ROAMER_PROBE_SOCKET="$session/control.sock" xcodebuild "${common[@]}" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 300 \
    -maximum-test-execution-time-allowance 300 \
    '-only-testing:HappyPianistAVPUITests/RecitalUITests/testRoamerCameraProbe' \
    -resultBundlePath "$out/probe.xcresult" test-without-building > "$out/guest-run.log" 2>&1
guest_status=$?
printf '%s\n' "$guest_status" > "$out/guest-run.exit"
wait "$host_pid"
host_status=$?
printf '%s\n' "$host_status" > "$out/host-run.exit"
host_pid=""
xcrun xcresulttool export attachments --path "$out/probe.xcresult" --output-path "$out/attachments"
cat "$out/host-run.log"
tail -35 "$out/guest-run.log"
[ "$guest_status" = 0 ] && [ "$host_status" = 0 ]
