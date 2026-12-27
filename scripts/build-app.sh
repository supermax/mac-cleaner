#!/bin/zsh
set -euo pipefail

project_dir=${0:A:h:h}
build_dir="$project_dir/.build/release"
app_dir="$project_dir/dist/DevSpace.app"
iconset_dir="$project_dir/dist/DevSpaceIcon.iconset"

rm -rf "$app_dir" "$iconset_dir"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources" "$iconset_dir"

swift build -c release --package-path "$project_dir"

for size in 16 32 128 256 512; do
  sips -s format png -z "$size" "$size" "$project_dir/Resources/DevSpaceIcon.svg" --out "$iconset_dir/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -s format png -z "$double" "$double" "$project_dir/Resources/DevSpaceIcon.svg" --out "$iconset_dir/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset_dir" -o "$app_dir/Contents/Resources/DevSpaceIcon.icns"
cp "$project_dir/Resources/Info.plist" "$app_dir/Contents/Info.plist"
cp "$build_dir/DevSpace" "$app_dir/Contents/MacOS/DevSpace"
chmod +x "$app_dir/Contents/MacOS/DevSpace"
rm -rf "$iconset_dir"

# Sign with the hardened runtime. "-" is ad-hoc; set DEVSPACE_SIGN_IDENTITY to an
# "Apple Development" identity so notification permission and the login item survive rebuilds.
codesign --force --options runtime --entitlements "$project_dir/Resources/DevSpace.entitlements" --sign "${DEVSPACE_SIGN_IDENTITY:--}" "$app_dir"
codesign --verify --deep --strict "$app_dir" || { echo "Signature verification failed for $app_dir" >&2; exit 1; }

echo "Built $app_dir"
