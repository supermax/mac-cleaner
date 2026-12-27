#!/bin/zsh
# Exercises scripts/install-app.sh in throwaway folders. Never touches /Applications.
set -uo pipefail

project_dir=${0:A:h:h}
installer="$project_dir/scripts/install-app.sh"
source_app="${DEVSPACE_TEST_SOURCE_APP:-$project_dir/dist/DevSpace.app}"
[[ -d "$source_app" ]] || { echo "Build first: ./scripts/build-app.sh"; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

tree_hash() { (cd "$1" && find . -type f -print0 | sort -z | xargs -0 shasum | shasum | cut -d' ' -f1) }

# Three distinguishable, validly signed builds.
make_build() {
  local name=$1
  ditto "$source_app" "$work/$name/DevSpace.app"
  print "$name" > "$work/$name/DevSpace.app/Contents/Resources/build-id.txt"
  codesign --force --sign - "$work/$name/DevSpace.app" >/dev/null 2>&1
}
make_build A; make_build B; make_build C

# A build whose signature no longer matches its contents.
ditto "$work/A/DevSpace.app" "$work/broken/DevSpace.app"
print extra > "$work/broken/DevSpace.app/Contents/Resources/added-after-signing.txt"

lock_file="$work/install.lock"
install_from() { # dir build [fail-step] [signal-step]
  DEVSPACE_INSTALL_DIR="$1" DEVSPACE_SOURCE_APP="$work/$2/DevSpace.app" DEVSPACE_NO_OPEN=1 DEVSPACE_FAIL_AT="${3:-}" \
    DEVSPACE_SIGNAL_AT="${4:-}" DEVSPACE_LOCK_FILE="$lock_file" "$installer" >"$work/last.log" 2>&1
}

check() { # name condition-description result
  if [[ $3 == 0 ]]; then print "PASS $1"; else print "FAIL $1: $2"; sed 's/^/    /' "$work/last.log"; failures=$((failures + 1)); fi
}

listing() { ls -A "$1" | tr '\n' ' ' }

# firstInstall
d=$(mktemp -d "$work/first.XXXX")
install_from "$d" A; rc=$?
[[ $rc == 0 && -d "$d/DevSpace.app" && ! -e "$d/.DevSpace.app.previous" ]]; ok=$?; check firstInstall "rc=$rc, contents: $(listing $d)" $ok

# upgradeKeepsBackup
install_from "$d" B; rc=$?
[[ $rc == 0 && $(tree_hash "$d/DevSpace.app") == $(tree_hash "$work/B/DevSpace.app") && $(tree_hash "$d/.DevSpace.app.previous") == $(tree_hash "$work/A/DevSpace.app") ]]; ok=$?
check upgradeKeepsBackup "rc=$rc, contents: $(listing $d)" $ok

# upgradeWithExistingBackup
install_from "$d" C; rc=$?
[[ $rc == 0 && $(tree_hash "$d/DevSpace.app") == $(tree_hash "$work/C/DevSpace.app") && $(tree_hash "$d/.DevSpace.app.previous") == $(tree_hash "$work/B/DevSpace.app") && $(listing "$d") == ".DevSpace.app.previous DevSpace.app " ]]; ok=$?
check upgradeWithExistingBackup "rc=$rc, contents: $(listing $d)" $ok

# failureAtEachSwapStepRollsBack
for step in 4a 4b 4c 5; do
  install_from "$d" A "$step"; rc=$?
  [[ $rc != 0 && $(tree_hash "$d/DevSpace.app") == $(tree_hash "$work/C/DevSpace.app") && $(tree_hash "$d/.DevSpace.app.previous") == $(tree_hash "$work/B/DevSpace.app") && $(listing "$d") == ".DevSpace.app.previous DevSpace.app " ]]; ok=$?
  check "failureAtEachSwapStepRollsBack[$step]" "rc=$rc, contents: $(listing $d)" $ok
done

# interruptDuringSwapRestores: Ctrl-C/TERM after the installed app was moved aside
for step in 4b 4c 5; do
  install_from "$d" A "" "$step"; rc=$?
  [[ $rc != 0 && $(tree_hash "$d/DevSpace.app") == $(tree_hash "$work/C/DevSpace.app") && $(tree_hash "$d/.DevSpace.app.previous") == $(tree_hash "$work/B/DevSpace.app") && $(listing "$d") == ".DevSpace.app.previous DevSpace.app " ]]; ok=$?
  check "interruptDuringSwapRestores[$step]" "rc=$rc, contents: $(listing $d)" $ok
done

# failureOnFirstInstall
for step in 4c 5; do
  e=$(mktemp -d "$work/empty.XXXX")
  install_from "$e" A "$step"; rc=$?
  [[ $rc != 0 && -z "$(ls -A "$e")" ]]; ok=$?; check "failureOnFirstInstall[$step]" "rc=$rc, contents: $(listing $e)" $ok
done

# recoversAfterKillBetweenSwapSteps: a kill -9 after 4b left no DevSpace.app, the working app in .previous
# and the older backup in .previous.old. A retry must put the working app back first.
for outcome in fail succeed; do
  k=$(mktemp -d "$work/killed.XXXX")
  ditto "$work/C/DevSpace.app" "$k/.DevSpace.app.previous"
  ditto "$work/B/DevSpace.app" "$k/.DevSpace.app.previous.old"
  if [[ $outcome == fail ]]; then
    install_from "$k" A 4c; rc=$?
    [[ $rc != 0 && $(tree_hash "$k/DevSpace.app") == $(tree_hash "$work/C/DevSpace.app") ]]; ok=$?
  else
    install_from "$k" A; rc=$?
    [[ $rc == 0 && $(tree_hash "$k/DevSpace.app") == $(tree_hash "$work/A/DevSpace.app") && $(tree_hash "$k/.DevSpace.app.previous") == $(tree_hash "$work/C/DevSpace.app") ]]; ok=$?
  fi
  check "recoversAfterKillBetweenSwapSteps[$outcome]" "rc=$rc, contents: $(listing $k)" $ok
done

# interruptRightAfterRenameRestores: a signal arriving between a rename and its bookkeeping still rolls back fully.
for step in 4a+ 4b+ 4c+; do
  install_from "$d" A "" "$step"; rc=$?
  [[ $rc != 0 && $(tree_hash "$d/DevSpace.app") == $(tree_hash "$work/C/DevSpace.app") && $(tree_hash "$d/.DevSpace.app.previous") == $(tree_hash "$work/B/DevSpace.app") && $(listing "$d") == ".DevSpace.app.previous DevSpace.app " ]]; ok=$?
  check "interruptRightAfterRenameRestores[$step]" "rc=$rc, contents: $(listing $d)" $ok
done

# concurrentInstallRefused: while another install holds the lock, nothing is touched.
before=$(tree_hash "$d")
: >> "$lock_file"; zsh -c 'zmodload zsh/system; zsystem flock "$1" && sleep 5' _ "$lock_file" &
holder=$!
sleep 0.5
install_from "$d" A; rc=$?
kill $holder 2>/dev/null; wait $holder 2>/dev/null
[[ $rc != 0 && $(tree_hash "$d") == "$before" ]]; ok=$?
check concurrentInstallRefused "rc=$rc, contents: $(listing $d)" $ok

# brokenStagedSignatureStops
before=$(tree_hash "$d")
install_from "$d" broken; rc=$?
[[ $rc != 0 && $(tree_hash "$d") == "$before" && $(listing "$d") == ".DevSpace.app.previous DevSpace.app " ]]; ok=$?
check brokenStagedSignatureStops "rc=$rc, contents: $(listing $d)" $ok

if (( failures > 0 )); then print "$failures failed"; exit 1; fi
print "All install tests passed"
