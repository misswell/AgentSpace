#!/bin/bash
# Exercises the shipped Worker as a real launchd job in the current user's GUI
# domain. This proves launchd spawning, socket readiness, status and exec without
# touching a system daemon. The system-domain/UserName/no-GUI/reboot gate remains
# a separate real-Mac acceptance run.
set -euo pipefail
export LC_ALL=C

repo="${AGENTSPACE_REPO:-$(cd "$(dirname "$0")/.." && pwd)}"
worker="${AGENTSPACE_WORKER_BINARY:-$repo/.build/debug/agentspace-worker}"
[ -x "$worker" ] || worker="$repo/.build/release/agentspace-worker"
[ -x "$worker" ] || { echo "build agentspace-worker first" >&2; exit 4; }

uid="$(/usr/bin/id -u)"
domain="gui/$uid"
suffix="$(/usr/bin/printf '%s' "$RANDOM$RANDOM$$" | /usr/bin/cut -c1-8)"
space_id="$(/usr/bin/uuidgen)"
root="/tmp/as-headless-$suffix"
runtime="$root/Runtime/$space_id"
socket="$runtime/worker.sock"
token_file="$runtime/token"
label="com.agentspace.AgentSpace.HeadlessSmoke.$suffix"
plist="$root/$label.plist"

cleanup() {
  /bin/launchctl kill SIGTERM "$domain/$label" >/dev/null 2>&1 || true
  /bin/launchctl bootout "$domain/$label" >/dev/null 2>&1 || true
  /bin/rm -rf "$root"
}
trap cleanup EXIT

mkdir -p "$runtime"
cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$label</string>
    <key>ProgramArguments</key>
    <array>
        <string>$worker</string>
        <string>--space-id</string>
        <string>$space_id</string>
        <string>--runtime-dir</string>
        <string>$root</string>
        <string>--headless</string>
        <string>--quiet</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$runtime/worker.out.log</string>
    <key>StandardErrorPath</key>
    <string>$runtime/worker.err.log</string>
    <key>ProcessType</key>
    <string>Background</string>
</dict>
</plist>
PLIST

/usr/bin/plutil -lint "$plist" >/dev/null
/bin/launchctl bootstrap "$domain" "$plist"

deadline=$((SECONDS + 20))
while [ "$SECONDS" -lt "$deadline" ]; do
  if [ -S "$socket" ] && [ -s "$token_file" ]; then break; fi
  sleep 0.1
done
[ -S "$socket" ] && [ -s "$token_file" ] || {
  echo "Worker socket did not become ready" >&2
  cat "$runtime/worker.err.log" >&2 || true
  exit 5
}

/usr/bin/python3 - "$socket" "$(/bin/cat "$token_file")" <<'PY'
import json, socket, sys

path, token = sys.argv[1:]

def call(method, params):
    request = {
        "protocol": 1,
        "requestId": method,
        "token": token,
        "method": method,
        "params": params,
    }
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(10)
        client.connect(path)
        client.sendall(json.dumps(request).encode() + b"\n")
        data = b""
        while b"\n" not in data:
            chunk = client.recv(65536)
            if not chunk:
                break
            data += chunk
    reply = json.loads(data)
    if not reply.get("ok"):
        raise SystemExit(f"{method} failed: {reply.get('error')}")
    return reply["result"]

status = call("status", {"resources": "summary"})
assert status["backend"] == "headless", status
assert status["state"] == "needsLogin", status
assert status["session"]["phase"] == "HEADLESS_RUNNING", status
assert status["capabilities"] == {
    "gui": False, "exec": True, "screenshot": False, "input": False
}, status

executed = call("exec", {"command": "printf launchd-headless-ok", "timeoutMs": 5000})
assert executed["exitCode"] == 0 and executed["stdout"] == "launchd-headless-ok", executed
print(json.dumps({
    "backend": status["backend"],
    "phase": status["session"]["phase"],
    "workerPid": status["workerPid"],
    "exec": executed["stdout"],
}, sort_keys=True))
PY

first_pid="$(/bin/launchctl print "$domain/$label" | /usr/bin/awk '/pid =/ {print $3; exit}')"
/bin/launchctl kickstart -k "$domain/$label"
sleep 1
second_pid="$(/bin/launchctl print "$domain/$label" | /usr/bin/awk '/pid =/ {print $3; exit}')"
[ -n "$first_pid" ] && [ -n "$second_pid" ] && [ "$first_pid" != "$second_pid" ] || {
  echo "launchd kickstart did not replace the Worker" >&2
  exit 6
}

/bin/launchctl kill SIGTERM "$domain/$label"
sleep 1
if [ -S "$socket" ]; then
  echo "Worker left its socket behind after a graceful stop" >&2
  exit 7
fi

echo "PASS: launchd headless Worker status + exec + restart + graceful stop"
