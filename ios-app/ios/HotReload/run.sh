#!/bin/bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
    echo "Usage: $0 SIMULATOR_UDID [today|meds|trends|log] [demo launch arguments...]" >&2
    exit 2
fi
device=$1
shift
tab=${1:-today}
if [[ $# -gt 0 ]]; then shift; fi
case "$tab" in today|meds|trends|log) ;; *) echo "Unknown tab: $tab" >&2; exit 2 ;; esac
cd "$(dirname "$0")"
here=$(pwd -P)
derived="$here/DerivedData"
bundle=com.pranaybop.log.hotreload

xcodebuild -project LogHotReload.xcodeproj -scheme LogHotReload -configuration Debug \
    -destination "platform=iOS Simulator,id=$device" -derivedDataPath "$derived" \
    -onlyUsePackageVersionsFromResolvedFile \
    EMIT_FRONTEND_COMMAND_LINES=YES SWIFT_ENABLE_COMPILATION_CACHING=NO \
    'OTHER_SWIFT_FLAGS=$(inherited) -DLOG_HOT_RELOAD -Xfrontend -force-public-linkage' build

xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$derived/Build/Products/Debug-iphonesimulator/LogHotReload.app"
build_log=$(find "$derived/Logs/Build" -type f -name '*.xcactivitylog' -print -quit)
if [[ -z "$build_log" ]]; then
    echo "Xcode did not produce a compiler log in $derived/Logs/Build" >&2
    exit 1
fi
app_dir=$(cd ../App && pwd -P)
SIMCTL_CHILD_NO_CACHING=1 SIMCTL_CHILD_INJECTION_DIRECTORIES="$app_dir/LogNative/Sources,$app_dir/App" \
    xcrun simctl launch --terminate-running-process --console-pty "$device" "$bundle" \
    -HotReloadingBuildLogsDir "$build_log" -demo "$tab" "$@" 2>&1 | tee "$derived/hot-reload.log"
