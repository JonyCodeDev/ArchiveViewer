#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
mode="${1:-standard}"
case "$mode" in standard|sanitizers|large) ;; *) echo "Usage: $0 [standard|sanitizers|large]" >&2; exit 2 ;; esac
# A temporary source copy avoids macOS Documents-folder authorization while
# XCTest symbolicates failures. No personal files or system settings are changed.
test_root="$(mktemp -d "${TMPDIR:-/tmp}/ArchiveViewer-test.XXXXXX")"
launch_services="/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister"
cleanup() {
  test_app="$test_root/DerivedData/Build/Products/Debug/ArchiveViewer.app"
  if [[ -d "$test_app" ]]; then "$launch_services" -u "$test_app" >/dev/null 2>&1 || true; fi
  rm -rf "$test_root"
}
trap cleanup EXIT
rsync -a --exclude .git --exclude 'DerivedData*' --exclude build "$project_root/" "$test_root/"
mkdir -p "$project_root/build/logs"
stamp="$(date +%Y%m%d-%H%M%S)"
extra=()
if [[ "$mode" == "large" ]]; then
  xcrun swift "$project_root/Scripts/GenerateLargeFixture.swift" \
    "$project_root/ArchiveViewerTests/Fixtures/test_read_format_rar.rar" /private/tmp/archiveviewer-large.rar
  extra=(-only-testing:ArchiveViewerTests/EngineTests/testOptionalLargeStreaming)
else
  extra=(-skip-testing:ArchiveViewerTests/EngineTests/testOptionalLargeStreaming)
fi
if [[ "$mode" == "sanitizers" ]]; then
  extra+=(-enableAddressSanitizer YES -enableUndefinedBehaviorSanitizer YES)
fi
xcodebuild -project "$test_root/ArchiveViewer.xcodeproj" -scheme ArchiveViewer \
  -configuration Debug -derivedDataPath "$test_root/DerivedData" \
  -destination 'platform=macOS,arch=arm64' "${extra[@]}" \
  -resultBundlePath "$project_root/build/Tests-$mode-$stamp.xcresult" test \
  2>&1 | tee "$project_root/build/logs/test-$mode-$stamp.log"
