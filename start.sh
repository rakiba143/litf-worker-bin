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
  export PORT="$EXT_PORT"
  echo "[worker] Starting Rust worker on $LITF_BIND and gateway on 0.0.0.0:$EXT_PORT"
  "$RUST_BIN" &
  RUST_PID=$!
  trap 'kill "$RUST_PID" 2>/dev/null || true' TERM INT
  for _ in $(seq 1 30); do
    if python3 -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8085/health', timeout=1)" >/dev/null 2>&1; then
      break
    fi
    sleep 0.25
  done
  python3 -u ./worker_gateway.py &
  GW_PID=$!
  wait "$GW_PID"
  STATUS=$?
  kill "$RUST_PID" 2>/dev/null || true
  exit "$STATUS"
fi

echo "[worker] Starting litf-api on $LITF_BIND"
exec "$RUST_BIN"
