#!/bin/bash
# start.sh — litf-api Render worker startup
# Proxy config: set LITF_PROXY_HOST (and optionally PORT/USER/PASS) in Render env vars
# Multiple proxies: set LITF_PROXIES_JSON = full JSON array string

export LITF_BIND="0.0.0.0:${PORT:-8080}"
export MALLOC_ARENA_MAX="${MALLOC_ARENA_MAX:-2}"

# ── Build config.local.json from env vars ─────────────────────────────────────
if [ -n "$LITF_PROXIES_JSON" ]; then
  # Admin passed full proxies array as JSON string
  # e.g. LITF_PROXIES_JSON = [{"enabled":true,"type":"http_connect","host":"p1.example","port":8080,"username":"u","password":"p"}]
  cat > config.local.json <<EOF
{
  "proxies": $LITF_PROXIES_JSON
}
EOF
  echo "[worker] Proxy config loaded from LITF_PROXIES_JSON"

elif [ -n "$LITF_PROXY_HOST" ]; then
  # Single proxy via individual env vars
  PORT_VAL=${LITF_PROXY_PORT:-8080}
  USER_VAL=${LITF_PROXY_USER:-}
  PASS_VAL=${LITF_PROXY_PASS:-}
  cat > config.local.json <<EOF
{
  "proxies": [
    {
      "enabled": true,
      "type": "http_connect",
      "host": "$LITF_PROXY_HOST",
      "port": $PORT_VAL,
      "username": "$USER_VAL",
      "password": "$PASS_VAL"
    }
  ]
}
EOF
  echo "[worker] Single proxy: $LITF_PROXY_HOST:$PORT_VAL"

else
  # No proxy — direct connection
  echo '{}' > config.local.json
  echo "[worker] No proxy configured — direct connection"
fi

RUST_BIN="./target/release/litf-api"
if [ -x "./litf-worker" ]; then
  RUST_BIN="./litf-worker"
fi

if [ -f "./worker_gateway.py" ] && command -v python3 >/dev/null 2>&1; then
  EXT_PORT="${PORT:-8080}"
  export LITF_BIND="127.0.0.1:8085"
  export WORKER_INTERNAL_URL="http://127.0.0.1:8085"
  export WORKER_REQUIRE_RUST="1"
  export LITF_PREPARED_SESSIONS="${LITF_PREPARED_SESSIONS:-0}"
  export RUST_BACKTRACE="${RUST_BACKTRACE:-0}"
  export PORT="$EXT_PORT"
  echo "[worker] Starting Rust worker on $LITF_BIND and gateway on 0.0.0.0:$EXT_PORT (prepared=$LITF_PREPARED_SESSIONS)"
  exec python3 -u - "$RUST_BIN" <<'PYEOF'
import os, signal, subprocess, sys, time, urllib.request

rust_bin = sys.argv[1]
stopping = False
rust_proc = None
gw_proc = None

def _stop(signum, _frame):
    global stopping
    stopping = True
    for p in (gw_proc, rust_proc):
        if p and p.poll() is None:
            try:
                p.terminate()
            except Exception:
                pass

signal.signal(signal.SIGTERM, _stop)
signal.signal(signal.SIGINT, _stop)

def _wait_rust_ready(proc, deadline_s=8.0):
    end = time.monotonic() + deadline_s
    while time.monotonic() < end and not stopping:
        if proc.poll() is not None:
            return False
        try:
            with urllib.request.urlopen("http://127.0.0.1:8085/health", timeout=1.0) as r:
                if r.status == 200:
                    return True
        except Exception:
            pass
        time.sleep(0.25)
    return False

rust_proc = subprocess.Popen([rust_bin])
_wait_rust_ready(rust_proc, 7.5)
gw_proc = subprocess.Popen(["python3", "-u", "./worker_gateway.py"])

win_start = time.monotonic()
crashes = 0
exit_code = 0

while not stopping:
    gw_rc = gw_proc.poll()
    if gw_rc is not None:
        exit_code = gw_rc
        break
    rust_rc = rust_proc.poll()
    if rust_rc is not None:
        now = time.monotonic()
        if now - win_start > 90.0:
            win_start = now
            crashes = 0
        crashes += 1
        print(f"[worker] ALERT: Rust worker exited (rc={rust_rc}, crash #{crashes}/6 in 90s)", flush=True)
        if crashes >= 6:
            exit_code = 1
            break
        time.sleep(1.0)
        if stopping:
            break
        rust_proc = subprocess.Popen([rust_bin])
        _wait_rust_ready(rust_proc, 7.5)
    time.sleep(0.5)

stopping = True
for p in (gw_proc, rust_proc):
    if p and p.poll() is None:
        try:
            p.terminate()
        except Exception:
            pass
for p in (gw_proc, rust_proc):
    if p:
        try:
            p.wait(timeout=4.0)
        except Exception:
            try:
                p.kill()
            except Exception:
                pass
sys.exit(exit_code)
PYEOF
fi

echo "[worker] Starting litf-api on $LITF_BIND"
exec "$RUST_BIN"
