#!/bin/zsh
# Runs DevSpace's checks.
#   ./scripts/test.sh          build and run the unit tests
#   ./scripts/test.sh --all    also build and sign the app, verify the signature, and test the installer
set -euo pipefail

project_dir=${0:A:h:h}
cd "$project_dir"

all=false
for arg in "$@"; do
  case "$arg" in
    --all) all=true ;;
    -h|--help) sed -n '2,4p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

echo "==> swift build"
swift build
echo "==> swift test"
swift test

if $all; then
  echo "==> build app"
  ./scripts/build-app.sh
  echo "==> verify signature"
  codesign --verify --deep --strict --verbose=2 dist/DevSpace.app
  plutil -lint dist/DevSpace.app/Contents/Info.plist
  echo "==> installer tests"
  ./scripts/test-install.sh
fi

echo "All checks passed."
