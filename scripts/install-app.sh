#!/bin/zsh
# Installs dist/DevSpace.app into /Applications (or $DEVSPACE_INSTALL_DIR), keeping the
# previous copy as .DevSpace.app.previous. Every swap is a same-volume rename inside the
# install folder, and any failure from the first rename on is rolled back.
set -uo pipefail

project_dir=${0:A:h:h}
source_app="${DEVSPACE_SOURCE_APP:-$project_dir/dist/DevSpace.app}"
install_dir="${DEVSPACE_INSTALL_DIR:-/Applications}"
app="$install_dir/DevSpace.app"
staging="$install_dir/.DevSpace.app.staging"
previous="$install_dir/.DevSpace.app.previous"
previous_old="$install_dir/.DevSpace.app.previous.old"
failed="$install_dir/.DevSpace.app.failed"
# One install at a time per install folder. Kept outside the folder so it never shows up there.
lock_file="${DEVSPACE_LOCK_FILE:-${TMPDIR:-/tmp}/devspace-install-$(print -rn -- "${install_dir:A}" | shasum | cut -c1-16).lock}"

die() { print -u2 "install-app: $1"; exit "${2:-1}"; }
# Test hook: DEVSPACE_FAIL_AT=4a|4b|4c|5 makes that step fail. Used only by scripts/test-install.sh.
hook() { [[ "${DEVSPACE_FAIL_AT:-}" != "$1" ]] }
# Test hook: DEVSPACE_SIGNAL_AT=4b|4c|5 sends this script SIGTERM just before that step, like Ctrl-C;
# 4a+|4b+|4c+ send it right after that step's rename, before its bookkeeping.
interrupt_hook() { [[ "${DEVSPACE_SIGNAL_AT:-}" == "$1" ]] && kill -TERM $$; return 0 }
verify() { codesign --verify --deep --strict "$1" >/dev/null 2>&1 }

[[ -d "$source_app" ]] || die "No app at $source_app. Run ./scripts/build-app.sh first."
[[ -d "$install_dir" ]] || die "Install folder $install_dir does not exist."

# Held until this script exits (the kernel releases it even after kill -9), so a second run can't
# recover or swap while this one is part-way through.
zmodload zsh/system || die "zsh/system is unavailable."
: >> "$lock_file" || die "Cannot create $lock_file"
zsystem flock -t 0 "$lock_file" 2>/dev/null || die "Another DevSpace install is running. Wait for it to finish."

# Recover from an earlier run that stopped part-way (e.g. kill -9, which no trap catches).
# Killed after 4b: no installed app, the working one sits in .previous. Put it back first,
# so the backup tidy-up below can never throw away the only working copy.
if [[ ! -e "$app" && -e "$previous" ]]; then
  mv "$previous" "$app" || die "Cannot restore $previous to $app"
fi
if [[ -e "$previous_old" ]]; then
  if [[ -e "$previous" ]]; then rm -rf "$previous_old"; else mv "$previous_old" "$previous" || die "Cannot tidy $previous_old"; fi
fi
rm -rf "$failed"

# 1. Stage.
rm -rf "$staging"
ditto "$source_app" "$staging" || { rm -rf "$staging"; die "Copying the app failed."; }

# 2. Verify the staged copy.
if ! verify "$staging" || ! plutil -lint -s "$staging/Contents/Info.plist"; then
  rm -rf "$staging"
  die "The new build's signature or Info.plist is invalid. Nothing was changed."
fi

# 3. Quit the installed copy if it is running. Never kill it.
executable="$app/Contents/MacOS/DevSpace"
if [[ -d "$app" ]] && pgrep -f "$executable" >/dev/null; then
  osascript -e "tell application \"$app\" to quit" >/dev/null 2>&1
  for _ in {1..30}; do
    pgrep -f "$executable" >/dev/null || break
    sleep 0.5
  done
  if pgrep -f "$executable" >/dev/null; then
    rm -rf "$staging"
    die "DevSpace is still running. Quit DevSpace and run again."
  fi
fi

# 4–5. Swap, with rollback of exactly the renames that happened.
moved_old_backup=0 moved_installed=0 placed_new=0 first_install=1
[[ -d "$app" ]] && first_install=0

rollback() {
  trap '' INT TERM HUP
  local step=$1 ok=1
  print -u2 "install-app: step $step failed, rolling back."
  if (( placed_new )); then
    if (( first_install )); then rm -rf "$app" || ok=0
    else mv "$app" "$failed" || ok=0; fi
  fi
  if (( moved_installed )); then mv "$previous" "$app" || ok=0; fi
  if (( moved_old_backup )); then mv "$previous_old" "$previous" || ok=0; fi
  rm -rf "$staging"
  if (( ! ok )); then
    print -u2 "install-app: ROLLBACK INCOMPLETE. Restore by hand:"
    (( moved_installed )) && print -u2 "  mv '$previous' '$app'"
    (( moved_old_backup )) && print -u2 "  mv '$previous_old' '$previous'"
    exit 2
  fi
  # The failed copy is our own reproducible build output.
  rm -rf "$failed"
  die "Install failed at step $step. The previous app was restored."
}

# From here on, Ctrl-C, a closed terminal or a kill puts everything back.
trap 'rollback interrupted' INT TERM HUP
# A rename and its bookkeeping happen together: a signal arriving between them is held until both are done,
# so rollback always knows exactly which renames happened.
interrupted=0
hold_signals() { trap 'interrupted=1' INT TERM HUP }
release_signals() { trap 'rollback interrupted' INT TERM HUP; (( interrupted )) && rollback interrupted; return 0 }

# 4a. Set aside the existing backup.
if [[ -e "$previous" ]]; then
  hold_signals
  { hook 4a && mv "$previous" "$previous_old" } || { release_signals; rollback 4a }
  interrupt_hook 4a+
  moved_old_backup=1
  release_signals
fi
interrupt_hook 4b
# 4b. Upgrade: move the installed app to the backup slot. First install: nothing to move.
if (( ! first_install )); then
  hold_signals
  { hook 4b && mv "$app" "$previous" } || { release_signals; rollback 4b }
  interrupt_hook 4b+
  moved_installed=1
  release_signals
fi
interrupt_hook 4c
# 4c. Put the new build in place.
hold_signals
{ hook 4c && mv "$staging" "$app" } || { release_signals; rollback 4c }
interrupt_hook 4c+
placed_new=1
release_signals

interrupt_hook 5
# 5. Verify the installed copy.
{ hook 5 && verify "$app" } || rollback 5

# 6. Success.
trap - INT TERM HUP
rm -rf "$previous_old" "$failed"
print "Installed $app"
if [[ "${DEVSPACE_NO_OPEN:-}" != 1 ]]; then open "$app"; fi
