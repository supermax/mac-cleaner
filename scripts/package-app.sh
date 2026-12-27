#!/bin/zsh
# Builds and signs dist/DevSpace.app, then zips it as dist/DevSpace-<version>.zip.
# The version comes from the first argument (e.g. a release tag like v1.2.0), else Info.plist.
set -euo pipefail

project_dir=${0:A:h:h}
cd "$project_dir"

./scripts/build-app.sh
version=${1:-$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)}
version=${version#v}
archive="dist/DevSpace-$version.zip"
rm -f "$archive"
ditto -c -k --keepParent dist/DevSpace.app "$archive"
echo "Packaged $archive"
