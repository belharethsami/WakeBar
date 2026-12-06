#!/bin/zsh

set -euo pipefail

project_dir="${0:A:h:h}"
dist_dir="$project_dir/dist"
app_bundle="$dist_dir/WakeBar.app"
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$project_dir/Resources/Info.plist")
dmg_path="$dist_dir/WakeBar-$version.dmg"

"$project_dir/scripts/build-app.sh" >/dev/null

stage_dir=$(mktemp -d /tmp/wakebar-dmg.XXXXXX)
trap 'rm -rf "$stage_dir"' EXIT

ditto "$app_bundle" "$stage_dir/WakeBar.app"
ln -s /Applications "$stage_dir/Applications"

rm -f "$dmg_path"
hdiutil create \
    -volname "WakeBar" \
    -srcfolder "$stage_dir" \
    -ov \
    -format UDZO \
    "$dmg_path" >/dev/null

print "$dmg_path"
