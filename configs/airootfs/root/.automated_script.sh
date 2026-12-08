#!/usr/bin/env bash
#
# Live ISO entry point on tty1: set up the live VT, run the configurator
# wizard, then hand off to the Python install orchestrator. Mirrors the
# stream/env contract from the previously-working installer:
#   - stdout teed to /var/log/sigmaos-install.log (CSI-stripped) AND to tty
#   - stderr direct to /dev/tty so gum (which draws its TUI on stderr)
#     renders correctly
#   - CLICOLOR_FORCE/FORCE_COLOR so gum emits ANSI even with stdout piped
#   - COLUMNS/LINES so gum picks up real terminal size
set -euo pipefail

# Inside kmscon this runs again on kmscon's pty: the wizard and the install
# are shown there, in real fonts, and tty1 waits.
[[ $(tty) == /dev/tty1 || ${SIGMAOS_KMSCON:-} == 1 ]] || exit 0

# The live boot hides the console's cursor (vt.global_cursor_default=0), so
# nothing blinks on the black screen before the installer draws. A shell left
# here after this script needs it back.
[[ ${SIGMAOS_KMSCON:-} == 1 ]] || trap 'printf "\e[?25h" >/dev/tty1 2>/dev/null' EXIT

# The N1x recovery boot entry is a diagnostic shell, never the installer: record
# the hardware probe, show how to reach the machine, and leave tty1 at a prompt.
if grep -qw 'sigmaos.n1x_recovery=1' /proc/cmdline; then
  /usr/local/sbin/sigmaos-n1x-live-probe || true
  exit 0
fi

export SIGMAOS_MIRROR="$(cat /root/sigmaos_mirror)"
if [[ -f /root/sigmaos_iso_ref ]]; then
  export SIGMAOS_ISO_REF="$(cat /root/sigmaos_iso_ref)"
fi
if [[ -f /usr/share/sigmaos-iso/package-targets ]]; then
  # shellcheck disable=SC1091
  source /usr/share/sigmaos-iso/package-targets
  export SIGMAOS_RUNTIME_PACKAGE SIGMAOS_SETTINGS_PACKAGE SIGMAOS_NVIM_PACKAGE
fi
export SIGMAOS_PATH=/usr/share/sigmaos
export SIGMAOS_INSTALL=$SIGMAOS_PATH/install
export SIGMAOS_INSTALL_LOG_FILE=/var/log/sigmaos-install.log
if [[ -f /usr/share/sigmaos-iso/install-debug ]]; then
  export SIGMAOS_INSTALL_DEBUG=1
fi

# gum's key hints ("enter submit") are hardcoded English and add nothing to
# prompts that already say what to do, so every widget leaves them off.
export GUM_CHOOSE_SHOW_HELP=false GUM_CONFIRM_SHOW_HELP=false GUM_FILTER_SHOW_HELP=false GUM_INPUT_SHOW_HELP=false

# Tokyo Night palette so the live VT matches the installed look, for the
# installs drawn on it (OEM and cidata). The console stays black, untouched,
# under an install kmscon draws.
set_tokyo_night_colors() {
  echo -en "\e]P01a1b26"; echo -en "\e]P1f7768e"; echo -en "\e]P29ece6a"
  echo -en "\e]P3e0af68"; echo -en "\e]P47aa2f7"; echo -en "\e]P5bb9af7"
  echo -en "\e]P67dcfff"; echo -en "\e]P7a9b1d6"; echo -en "\e]P8414868"
  echo -en "\e]P9f7768e"; echo -en "\e]PA9ece6a"; echo -en "\e]PBe0af68"
  echo -en "\e]PC7aa2f7"; echo -en "\e]PDbb9af7"; echo -en "\e]PE7dcfff"
  echo -en "\e]PFc0caf5"
  echo -en "\033[0m"
  clear
} >/dev/tty # not into the install log, which stdout is copied to by then

mkdir -p /var/log
touch "$SIGMAOS_INSTALL_LOG_FILE"

export COLUMNS=$(tput cols)
export LINES=$(tput lines)
exec > >(tee >(sed -u 's/\x1b\[[0-9;?]*[A-Za-z]//g' >>"$SIGMAOS_INSTALL_LOG_FILE") 2>/dev/null) 2>/dev/tty
export CLICOLOR_FORCE=1
export FORCE_COLOR=1

if [[ ${SIGMAOS_INSTALL_DEBUG:-} == "1" ]]; then
  echo "=== SigmaOS ISO debug build ==="
  [[ -f /usr/share/sigmaos-iso/build-info ]] && cat /usr/share/sigmaos-iso/build-info
  pacman -Q sigmaos-settings sigmaos-keyring 2>/dev/null || true
  echo "================================"
fi

# Warm the page cache for the root image and bundled packages while the user
# works through the wizard. The install writes a multi-GB root image to the
# target and then pacstraps a few packages out of the offline mirror; on media
# slower than the target the install is read-bound and every byte cached here
# is a byte it never waits for. On faster media this costs nothing but
# otherwise-idle bandwidth: the medium is untouched while the user types, and
# the target disk it writes to later is a different device.
#
# Clean page cache only, so the kernel reclaims it under pressure instead of
# OOMing, and a budget so small machines never evict what was just warmed.
# Set SIGMAOS_NO_PREFETCH=1 to A/B the same ISO with this disabled.
warm_offline_mirror() {
  local mirror=/var/cache/sigmaos/mirror/offline
  local budget_kb spent_kb=0 size_kb path
  # The orchestrator's ROOT_IMAGE.
  local image=/run/archiso/bootmnt/arch/$(uname -m)/sigmaos-root.img.zst

  [[ ${SIGMAOS_NO_PREFETCH:-} == 1 ]] && return 0

  budget_kb=$(($(awk '/^MemAvailable:/ { print $2 }' /proc/meminfo) / 2))
  ((budget_kb > 262144)) || return 0

  # sigmaos-mirror-verify.service and then sigmaos-root-image-verify.service
  # (started at boot) read the shipped mirror and the whole image as they hash
  # them, and two readers on one USB stick seek against each other: let both
  # finish first, whatever their verdict. Wait on their start jobs, not on
  # is-active: while the mirror is hashed the image's job is queued behind it
  # (Before=) and that unit still reads inactive. The image's pass is the
  # warm-up for the image too; the read below then keeps it cached.
  while [[ -n $(systemctl list-jobs --no-legend sigmaos-mirror-verify.service \
    sigmaos-root-image-verify.service 2>/dev/null) ]]; do
    sleep 1
  done

  # The image first, and only when all of it fits: a second read of pages
  # the verify just cached keeps them cached through the install. When it does
  # not fit, leave the cache alone. sigmaos-image-write writes whatever part
  # of the image is still cached first and reads the rest once; re-reading
  # the head here, or the mirror after it, would only evict the part the
  # verify left behind (on a 4 GB machine, most of what was cached).
  if [[ -f $image ]]; then
    size_kb=$(du -k -- "$image" | cut -f1)
    ((size_kb > budget_kb)) && return 0
    cat -- "$image" >/dev/null 2>&1 || true
    spent_kb=$size_kb
  fi

  [[ -d $mirror ]] || return 0

  # Then the mirror, largest first: when the budget cannot cover all of it
  # this still front-loads the bytes that dominate.
  while read -r size_kb path; do
    ((spent_kb + size_kb > budget_kb)) && continue
    cat -- "$path" >/dev/null 2>&1 || true
    spent_kb=$((spent_kb + size_kb))
  done < <(du -k "$mirror"/*.pkg.tar.zst 2>/dev/null | sort -rn)
}

# Inside kmscon the tty1 run is still warming the cache.
if [[ ${SIGMAOS_KMSCON:-} != 1 ]]; then
  warm_offline_mirror &
  warm_pid=$!
  trap 'kill "$warm_pid" 2>/dev/null; printf "\e[?25h" >/dev/tty1 2>/dev/null' EXIT
fi

cd /root
# Autoinstall: a cidata drive carrying the configurator's own output files
# stands in for the wizard. sigmaos-cidata-load copies them into /root and
# everything downstream runs the ordinary path against ordinary inputs.
if [[ -f /usr/share/sigmaos-iso/oem-install ]]; then
  export SIGMAOS_UI_INTERACTIVE=no
  set_tokyo_night_colors
  ./configurator --oem
elif [[ ${SIGMAOS_KMSCON:-} == 1 ]]; then
  # The tty1 run already looked for cidata.
  ./configurator && status=0 || status=$?
  # A retry from the shell left after an abort: that shell, not kmscon's
  # command, gets the relaunch request, so end it to end kmscon.
  if ((status == 75)) && [[ -n ${SIGMAOS_KMSCON_SHELL:-} ]]; then
    kill -HUP "$SIGMAOS_KMSCON_SHELL" 2>/dev/null || true
  fi
  ((status == 0)) || exit "$status"
elif /usr/local/bin/sigmaos-cidata-load; then
  set_tokyo_night_colors
  echo "Autoinstall configuration found on cidata drive; skipping the configurator."
  export SIGMAOS_UI_INTERACTIVE=no
else
  # The wizard and the whole install run in kmscon, which runs this script
  # again: fonts with every script the installer speaks, the same on every
  # machine, where the console has one bitmap font and cannot draw Chinese,
  # Japanese or Korean at all. The launcher is the runtime's own, the one
  # first-boot owner setup is drawn with.
  # shellcheck disable=SC1091
  source /usr/share/sigmaos-iso/kmscon.sh

  # The script exits 75 to ask for a relaunch; anything else that is not
  # success leaves a shell in kmscon, so an abort's message stays readable and
  # the installer can be rerun in its language. The shell keeps this PID, so a
  # retry from it that asks for a relaunch can hang it up, which ends kmscon.
  inner='"$@"; status=$?; ((status == 0 || status == 75)) && exit $status; export SIGMAOS_KMSCON_SHELL=$$; exec bash -l'

  # kmscon takes its layout and font once, at its start: the configurator
  # exits 75 with its answers saved to have it started again with the layout
  # and language just picked. Before any are, US and the language an ISO
  # presets (presets/<code>.json).
  mkdir -p /run/sigmaos-iso
  while true; do
    keymap=us language=$(jq -r '.language // empty' /usr/share/sigmaos-iso/preset.json 2>/dev/null || true)
    if [[ -r /run/sigmaos-iso/kmscon-resume ]]; then
      { read -r keymap; read -r language; } < <(bash -c 'source "$1"; printf "%s\n%s\n" "${keyboard:-us}" "${language:-}"' _ /run/sigmaos-iso/kmscon-resume)
    fi
    sigmaos_kmscon /run/sigmaos-iso/kmscon.log "$keymap" "$language" "" /bin/bash -c "$inner" _ /root/.automated_script.sh
    # Without a relaunch asked for, the installer ran to its end in kmscon.
    [[ -e /run/sigmaos-iso/kmscon-resume ]] || exit 0
  done
fi

# Deferred-provisioning installs skip the celebration/reboot prompt and reboot on
# their own — the owner completes setup at first boot. Signalled by the config's
# defer_provisioning flag (interactive) or the defer-provisioning marker (cidata).
# Parse the flag with jq (the same JSON semantics the orchestrator uses) rather
# than a line regex, so a reformatted config can't read as a direct install.
if [[ -f /root/defer-provisioning ]] ||
  [[ "$(jq -r '.sigmaos_install.defer_provisioning // false' /root/user_configuration.json 2>/dev/null)" == "true" ]]; then
  export SIGMAOS_UI_DEFER_PROVISIONING=yes
fi

# The dashboard speaks the language picked in the configurator, or named by an
# autoinstall configuration.
SIGMAOS_ISO_LANGUAGE="$(jq -r '.sigmaos_install.language // "en"' /root/user_configuration.json 2>/dev/null || echo en)"
export SIGMAOS_ISO_LANGUAGE

# The foreground dashboard is now the sole visible install UI owner. It starts
# the actual installer as a non-interactive child, logs child output, waits for
# completion, then renders the final installed-time/reboot prompt itself.
export SIGMAOS_DASHBOARD_TTY="$(tty)"
rm -f /run/sigmaos-install/state.json
/usr/local/bin/sigmaos-install-dashboard \
  "$SIGMAOS_INSTALL_LOG_FILE" \
  /run/sigmaos-install/state.json \
  -- \
  /usr/local/bin/sigmaos-iso-install \
    --config /root/user_configuration.json \
    --creds /root/user_credentials.json \
    --encrypt-file /root/user_encrypt_installation.txt \
    --authorized-keys-file /root/authorized_keys \
    --tailscale-authkey-file /root/tailscale_authkey \
    --defer-provisioning-file /root/defer-provisioning \
    --oem-dir /usr/share/sigmaos-iso/oem
