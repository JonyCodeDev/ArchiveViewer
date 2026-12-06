#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
configuration="${1:-Release}"
case "$configuration" in Release|Debug) ;; *) echo "Usage: $0 [Release|Debug]" >&2; exit 2 ;; esac
output_dir="$project_root/build/$configuration"
app_path="$output_dir/ArchiveViewer.app"
mkdir -p "$project_root/build/logs"
# The output directory is outside DerivedData, so Xcode's clean action does not
# remove an older bundle there. Recreate this one generated app bundle to avoid
# shipping stale resources after asset or Info.plist changes.
rm -rf "$app_path"
xcodebuild -project "$project_root/ArchiveViewer.xcodeproj" -scheme ArchiveViewer \
  -configuration "$configuration" -derivedDataPath "$project_root/DerivedData" \
  CONFIGURATION_BUILD_DIR="$output_dir" build \
  2>&1 | tee "$project_root/build/logs/build-$configuration.log"
codesign --verify --deep --strict "$app_path"
echo "App: $app_path"
