#!/bin/bash
# Read-only real-Mac integration check. The person performs all GUI and VPN actions.
set -euo pipefail
export LC_ALL=C

mode="${1:-forward}"
case "$mode" in
  forward|reverse|check) ;;
  *) echo "Usage: $0 [forward|reverse|check]" >&2; exit 2 ;;
esac

# Compare profile identities in memory. Profile names, addresses in routes/DNS,
# and raw logs stay off stdout.
connected_profiles() {
  /usr/sbin/scutil --nc list | /usr/bin/awk '
    NR == 1 && /^Available network connection services/ { header = 1 }
    header && /\[VPN:/ {
      if ($1 == "*") { status = $2; id = $3 }
      else { status = $1; id = $2 }
      if (status == "(Connected)") print id
    }
    END { if (!header) exit 1 }
  '
}

wait_for_step() {
  printf '\n%s\n' "$1"
  read -r -p "Press Return after the step, or Ctrl-C to stop. " _
}

report() {
  local stage="$1" live missing=0 profile
  live="$(connected_profiles)"
  while IFS= read -r profile; do
    if ! /usr/bin/grep -Fxq "$profile" <<<"$live"; then missing=$((missing + 1)); fi
  done <<<"$baseline"
  printf '%s: %d baseline VPN connection(s) no longer connected\n' "$stage" "$missing"
  if [ "$missing" -gt 0 ] && [ -z "$first_loss" ]; then first_loss="$stage"; fi

  local lo0
  lo0="$(/sbin/ifconfig lo0 inet | /usr/bin/awk '$1 == "inet" {print $2}' | /usr/bin/sort)"
  if [ "$lo0" = "$baseline_lo0" ]; then
    echo "  lo0 IPv4 addresses match the baseline"
  else
    echo "  lo0 IPv4 addresses changed"
    addresses_changed=1
  fi
}

openvpn_logged() {
  local event="$1"
  /usr/bin/log show --start "$start" --style compact \
    --predicate "process == \"org.openvpn.client.app.nip\" AND eventMessage CONTAINS \"[FUS]\" AND eventMessage CONTAINS \"$event\"" 2>/dev/null |
    /usr/bin/awk -v event="$event" '/^[0-9]/ && index($0, event) { found = 1 } END { exit !found }'
}

start="$(date '+%Y-%m-%d %H:%M:%S')"
if [ "$mode" = "reverse" ]; then
  wait_for_step "Start the Agent desktop in Standard Screen Sharing, then connect the VPN from the main account."
fi
baseline="$(connected_profiles)"
if [ -z "$baseline" ]; then
  if [ "$mode" = "reverse" ] && openvpn_logged "refusing creds-load and dropping tunnel"; then
    echo "OpenVPN refused to start because the console user differed from the VPN owner."
    exit 4
  fi
  echo "No connected VPN is visible to macOS. Connect the VPN manually before taking the baseline." >&2
  exit 3
fi
baseline_lo0="$(/sbin/ifconfig lo0 inet | /usr/bin/awk '$1 == "inet" {print $2}' | /usr/bin/sort)"
first_loss=""
addresses_changed=0
report "Baseline"
[ "$mode" = "check" ] && exit 0

if [ "$mode" = "forward" ]; then
  wait_for_step "Launch the AgentSpace version under test, without signing in yet."
  report "After launching AgentSpace"
  wait_for_step "Sign in using Standard Screen Sharing. Keep that window open until AgentSpace sees the desktop."
  report "After sign-in, window still open"
fi
wait_for_step "Close only the Screen Sharing connection window. Leave the Agent desktop signed in."
report "After closing the window"
wait_for_step "If this is a dedicated test desktop, sign out of it through macOS. Otherwise leave it signed in and skip this step."
report "After the sign-out step"

if openvpn_logged "disconnecting VPN"; then
  echo "OpenVPN recorded a console-user change as a disconnect trigger during the test."
else
  echo "No readable OpenVPN console-user disconnect message was found in this interval."
fi

printf 'First VPN loss observed: %s\n' "${first_loss:-none}"
if [ "$addresses_changed" -ne 0 ]; then exit 1; fi
if [ -n "$first_loss" ]; then exit 4; fi
