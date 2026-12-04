#!/bin/bash
# Real-Mac acceptance helper. It does not reboot the Mac. Run --prepare, reboot
# and stay on the main account, then run --after-reboot. Reboots are deliberately
# left to the person because this script cannot survive the process.
set -euo pipefail
export LC_ALL=C

usage() {
  cat >&2 <<'EOF'
Usage: headless-native-verify.sh --account NAME --phase prepare|after-reboot [options]

Options:
  --expect headless|nativeAqua   Expected live backend (default: headless)
  --out DIRECTORY               Evidence directory (default: ~/Documents/AgentSpace Headless Verification)
  --cli PATH                    agentspace executable (default: installed app, then repository build)
EOF
  exit 2
}

account=""
phase=""
expected="headless"
out_dir="${HOME}/Documents/AgentSpace Headless Verification"
cli="${AGENTSPACE_CLI:-/Applications/AgentSpace.app/Contents/Helpers/agentspace}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --account) [ "$#" -ge 2 ] || usage; account="$2"; shift 2 ;;
    --phase) [ "$#" -ge 2 ] || usage; phase="$2"; shift 2 ;;
    --expect) [ "$#" -ge 2 ] || usage; expected="$2"; shift 2 ;;
    --out) [ "$#" -ge 2 ] || usage; out_dir="$2"; shift 2 ;;
    --cli) [ "$#" -ge 2 ] || usage; cli="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "unknown argument: $1" >&2; usage ;;
  esac
done

[ -n "$account" ] || usage
case "$phase" in prepare|after-reboot) ;; *) usage ;; esac
case "$expected" in headless|nativeAqua) ;; *) usage ;; esac
if [ ! -x "$cli" ]; then
  cli="${AGENTSPACE_REPO:-$PWD}/.build/release/agentspace"
fi
[ -x "$cli" ] || { echo "agentspace executable not found; pass --cli PATH" >&2; exit 4; }

mkdir -p "$out_dir"
stamp="$(date '+%Y%m%d-%H%M%S')"
report="$out_dir/$phase-$stamp.txt"
baseline_vpn="$out_dir/vpn-before-$stamp.txt"
baseline_lo0="$out_dir/lo0-before-$stamp.txt"
baseline_network="$out_dir/network-before-$stamp.txt"
baseline_extensions="$out_dir/system-extensions-before-$stamp.txt"
vpn_monitor_pid=""
vpn_monitor_stop="$out_dir/vpn-monitor-stop-$stamp"
vpn_monitor_failure="$out_dir/vpn-monitor-failed-$stamp"
vpn_monitor_report="$out_dir/vpn-monitor-$stamp.txt"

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

loopback_addresses() {
  /sbin/ifconfig lo0 inet | /usr/bin/awk '$1 == "inet" {print $2}' | /usr/bin/sort
}

network_signature() {
  printf 'default-route\n'
  /sbin/route -n get default 2>/dev/null \
    | /usr/bin/awk '$1 == "gateway:" || $1 == "interface:" {print}'
  printf 'dns\n'
  /usr/sbin/scutil --dns \
    | /usr/bin/awk '/resolver #[0-9]+$|nameserver\[[0-9]+\]/ {print}'
  printf 'interfaces\n'
  /sbin/ifconfig -a \
    | /usr/bin/awk '
        /^[^[:space:]]/ { name = $1; sub(/:$/, "", name) }
        $1 == "inet" || $1 == "inet6" { print name, $1, $2 }
      ' \
    | /usr/bin/sort
}

system_extensions_signature() {
  /usr/bin/systemextensionsctl list 2>/dev/null \
    | /usr/bin/awk 'NF { print }'
}

stop_vpn_monitor() {
  [ -n "$vpn_monitor_pid" ] || return 0
  : > "$vpn_monitor_stop"
  wait "$vpn_monitor_pid" 2>/dev/null || true
  vpn_monitor_pid=""
}

start_vpn_monitor() {
  rm -f "$vpn_monitor_stop" "$vpn_monitor_failure" "$vpn_monitor_report"
  : > "$vpn_monitor_report"
  (
    while [ ! -e "$vpn_monitor_stop" ]; do
      if ! connected_profiles > "$out_dir/vpn-monitor-sample-$stamp.txt"; then
        printf 'FAIL: scutil could not return the VPN inventory\n' >> "$vpn_monitor_report"
        : > "$vpn_monitor_failure"
        break
      fi
      if ! cmp -s "$baseline_vpn" "$out_dir/vpn-monitor-sample-$stamp.txt"; then
        {
          printf 'FAIL: the connected VPN profile set changed during the lifecycle test\n'
          diff -u "$baseline_vpn" "$out_dir/vpn-monitor-sample-$stamp.txt" || true
        } >> "$vpn_monitor_report"
        : > "$vpn_monitor_failure"
        break
      fi
      sleep 0.5
    done
  ) &
  vpn_monitor_pid=$!
}

cleanup() {
  stop_vpn_monitor
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

note() {
  printf '%s\n' "$*" | tee -a "$report"
}

status_json() {
  "$cli" status "$account" --json
}

wait_for_backend() {
  local deadline=$((SECONDS + 60)) body backend
  while [ "$SECONDS" -lt "$deadline" ]; do
    if body="$(status_json 2>/dev/null)"; then
      backend="$(printf '%s' "$body" | /usr/bin/jq -r '.backend // empty')"
      if [ "$backend" = "$expected" ]; then
        printf '%s\n' "$body"
        return 0
      fi
    fi
    sleep 1
  done
  return 1
}

note "phase: $phase"
note "account: $account"
note "expected backend: $expected"
note "cli: $cli"
connected_profiles > "$baseline_vpn"
loopback_addresses > "$baseline_lo0"
network_signature > "$baseline_network"
system_extensions_signature > "$baseline_extensions"
note "baseline VPN profiles: $(wc -l < "$baseline_vpn" | tr -d ' ')"
note "baseline lo0 addresses: $(tr '\n' ' ' < "$baseline_lo0")"
if [ ! -s "$baseline_vpn" ]; then
  note "FAIL: no VPN profile is connected; connect the main account's VPN before this acceptance run"
  exit 8
fi

if [ "$phase" = "prepare" ]; then
  start_vpn_monitor
  note "starting the Worker through the privileged helper"
  "$cli" start "$account" --json | tee -a "$report"
fi

body="$(wait_for_backend)" || {
  note "FAIL: the expected backend did not become ready within 60 seconds"
  exit 5
}
printf '%s\n' "$body" >> "$report"

account_json="$("$cli" accounts --json)"
uid="$(printf '%s' "$account_json" | /usr/bin/jq -r --arg n "$account" '
  (.accounts // .spaces // [])[] | select(.name == $n) | .uid' | /usr/bin/sed -n '1p')"
space_id="$(printf '%s' "$account_json" | /usr/bin/jq -r --arg n "$account" '
  (.accounts // .spaces // [])[] | select(.name == $n) | .id' | /usr/bin/sed -n '1p')"
username="$(printf '%s' "$account_json" | /usr/bin/jq -r --arg n "$account" '
  (.accounts // .spaces // [])[] | select(.name == $n) | .username' | /usr/bin/sed -n '1p')"
[ -n "$uid" ] && [ "$uid" != "null" ] || { note "FAIL: account not found"; exit 4; }
[ -n "$space_id" ] && [ "$space_id" != "null" ] || { note "FAIL: account id not found"; exit 4; }
[ -n "$username" ] && [ "$username" != "null" ] || { note "FAIL: account username not found"; exit 4; }

if /bin/launchctl print "gui/$uid" >/dev/null 2>&1; then
  note "GUI domain: present"
else
  note "GUI domain: absent"
fi

if [ "$expected" = "headless" ]; then
  if /bin/launchctl print "gui/$uid" >/dev/null 2>&1; then
    note "FAIL: expected no GUI session, but gui/$uid is present"
    exit 6
  fi
  plist="/Library/LaunchDaemons/com.agentspace.AgentSpace.Worker.$space_id.plist"
  [ -f "$plist" ] && [ ! -L "$plist" ] || {
    note "FAIL: the account has no regular system LaunchDaemon plist at $plist"
    exit 6
  }
  owner="$(/usr/bin/stat -f '%Su' "$plist")"
  mode="$(/usr/bin/stat -f '%Lp' "$plist")"
  [ "$owner" = "root" ] && [ "$mode" = "644" ] || {
    note "FAIL: the headless plist is not root-owned mode 644 ($owner:$mode)"
    exit 6
  }
  /usr/bin/plutil -lint "$plist" >/dev/null
  plist_json="$(/usr/bin/plutil -convert json -o - "$plist")"
  /usr/bin/jq -e --arg user "$username" '
    .RunAtLoad == true
    and .UserName == $user
    and ((.ProgramArguments | index("--headless")) != null)
    and ((has("LimitLoadToSessionType")) | not)
  ' <<< "$plist_json" >/dev/null || {
    note "FAIL: the headless plist does not describe the expected system Worker"
    exit 6
  }
  printf '%s\n' "$plist_json" >> "$report"
  /usr/bin/jq -e '.backend == "headless" and .capabilities.gui == false
    and .capabilities.exec == true and .state == "needsLogin"' \
    <<< "$body" >/dev/null || {
      note "FAIL: status did not report the headless capability contract"
      exit 6
    }
  exec_json="$("$cli" exec "$account" 'printf headless-ok' --json)"
  printf '%s\n' "$exec_json" >> "$report"
  /usr/bin/jq -e '.exitCode == 0 and .stdout == "headless-ok"' \
    <<< "$exec_json" >/dev/null || {
      note "FAIL: headless exec did not run as the attached account"
      exit 7
    }
  refusal="$("$cli" screenshot "$account" --json 2>&1 || true)"
  printf '%s\n' "$refusal" >> "$report"
  if ! /usr/bin/grep -q "NO_WINDOW_SERVER" <<< "$refusal"; then
    note "FAIL: GUI screenshot was not refused with NO_WINDOW_SERVER"
    exit 7
  fi
else
  /bin/launchctl print "gui/$uid" >/dev/null 2>&1 || {
    note "FAIL: expected a GUI session, but gui/$uid is absent"
    exit 6
  }
  /usr/bin/jq -e '.backend == "nativeAqua" and .session.verdict == "usable"
    and .desktop.ready == true' <<< "$body" >/dev/null || {
      note "FAIL: existing Aqua desktop was not reused"
      exit 6
    }
fi

if [ "$phase" = "prepare" ]; then
  "$cli" stop "$account" --json | tee -a "$report"
  sleep 2
  "$cli" start "$account" --json | tee -a "$report"
  body="$(wait_for_backend)" || {
    note "FAIL: repeat start did not return to $expected"
    exit 5
  }
  stop_vpn_monitor
  if [ -e "$vpn_monitor_failure" ]; then
    note "FAIL: the connected VPN changed during start, stop and restart"
    cat "$vpn_monitor_report" >> "$report"
    exit 8
  fi
  note "continuous VPN monitor: $(cat "$vpn_monitor_report")"
fi

connected_profiles > "$out_dir/vpn-after-$stamp.txt"
loopback_addresses > "$out_dir/lo0-after-$stamp.txt"
network_signature > "$out_dir/network-after-$stamp.txt"
system_extensions_signature > "$out_dir/system-extensions-after-$stamp.txt"
if ! diff -u "$baseline_vpn" "$out_dir/vpn-after-$stamp.txt" >> "$report"; then
  note "FAIL: connected VPN profile set changed"
  exit 8
fi
if ! diff -u "$baseline_lo0" "$out_dir/lo0-after-$stamp.txt" >> "$report"; then
  note "FAIL: lo0 IPv4 address set changed"
  exit 8
fi
if ! diff -u "$baseline_network" "$out_dir/network-after-$stamp.txt" >> "$report"; then
  note "FAIL: default route, DNS or interface address set changed"
  exit 8
fi
if ! diff -u "$baseline_extensions" "$out_dir/system-extensions-after-$stamp.txt" >> "$report"; then
  note "FAIL: System Extension inventory changed"
  exit 8
fi

note "PASS: backend, exec refusal boundary, repeat lifecycle, VPN, route, DNS, interface, lo0 and System Extension checks"
note "evidence: $report"
