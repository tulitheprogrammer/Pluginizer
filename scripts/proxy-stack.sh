#!/usr/bin/env bash
set -euo pipefail

# ── Proxy Stack Launcher ──────────────────────────────────────────────────
# Starts Lore AI Gateway, LiteLLM, and optionally Headroom AI Proxy,
# each in the background with its own log file.
#
# Usage:
#   ./scripts/proxy-stack.sh              # start all
#   ./scripts/proxy-stack.sh stop          # kill all
#   ./scripts/proxy-stack.sh logs          # follow combined log
#
# On Ctrl+C (SIGINT), kills all background services and waits for cleanup.
# ────────────────────────────────────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
LOGS_DIR="$PROJECT_ROOT/logs"
mkdir -p "$LOGS_DIR"

# Ports each service binds to — used to kill stale processes before starting.
PORTS_NAMES=(lore litellm headroom)
PORTS_VALUES=(3207 4000 8787)

# ── Helpers ────────────────────────────────────────────────────────────────

kill_stale() {
  local port=$1 name=$2
  local pids
  pids=$(lsof -ti ":$port" 2>/dev/null || true)
  if [ -n "$pids" ]; then
    echo "  [kill] stale $name (PIDs $pids on :$port)"
    # shellcheck disable=SC2086  # intentional word-split
    kill $pids 2>/dev/null || true
    # Wait for the port to be released
    for i in $(seq 1 10); do
      if ! lsof -ti ":$port" >/dev/null 2>&1; then
        break
      fi
      sleep 0.2
    done
  fi
}

cleanup() {
  echo ""
  echo "⏹  Shutting down proxy stack..."
  for (( _i=0; _i<${#PORTS_NAMES[@]}; _i++ )); do
    local name="${PORTS_NAMES[$_i]}" port="${PORTS_VALUES[$_i]}"
    local pids
    pids=$(lsof -ti ":$port" 2>/dev/null || true)
    if [ -n "$pids" ]; then
      echo "  [stop] $name (PIDs $pids)"
      # shellcheck disable=SC2086  # intentional word-split
      kill $pids 2>/dev/null || true
    fi
  done
  wait 2>/dev/null || true
  echo "☑  All services stopped."
  exit 0
}

# ── Commands ───────────────────────────────────────────────────────────────

stop_all() {
  cleanup
  exit 0
}

follow_logs() {
  # Use multitail if available, otherwise tail
  if command -v multitail >/dev/null 2>&1; then
    exec multitail "$LOGS_DIR"/lore.log "$LOGS_DIR"/headroom.log "$LOGS_DIR"/litellm.log
  else
    echo "── Lore Gateway ──────────────────────"
    tail -f "$LOGS_DIR/lore.log" &
    echo "── LiteLLM ──────────────────────────"
    exec tail -f "$LOGS_DIR/litellm.log" &
    echo "── Headroom ──────────────────────────"
    exec tail -f "$LOGS_DIR/headroom.log"
  fi
}

# ── Main ───────────────────────────────────────────────────────────────────

trap cleanup SIGINT SIGTERM EXIT

case "${1:-start}" in
  stop)
    stop_all
    ;;
  logs)
    follow_logs
    ;;
  start|*)
    echo "🚀 Starting proxy stack..."

    # Kill any stale processes on our ports
    for (( _i=0; _i<${#PORTS_NAMES[@]}; _i++ )); do
      kill_stale "${PORTS_VALUES[$_i]}" "${PORTS_NAMES[$_i]}"
    done

    # ── LiteLLM ──────────────────────────────────────────────────────────
    echo "  [start] LiteLLM Proxy (port 4000)"
    cd "$PROJECT_ROOT"
    litellm --config ./.litellm_config.yaml > "$LOGS_DIR/litellm.log" 2>&1 &
    echo $! > "$LOGS_DIR/litellm.pid"

    # ── Headroom AI Proxy (optional) ─────────────────────────────────────
    echo "  [start] Headroom AI Proxy (port 8787)"
    cd "$PROJECT_ROOT"
    headroom proxy --openai-api-url http://localhost:4000/v1 --no-memory-context > "$LOGS_DIR/headroom.log" 2>&1 &
    echo $! > "$LOGS_DIR/headroom.pid"

    # ── Lore AI Gateway ──────────────────────────────────────────────────
    echo "  [start] Lore AI Gateway (port 3207)"
    # Lore reads .lore.json from cwd; assumes `lore` CLI is on PATH
    cd "$PROJECT_ROOT"
    lore start --local --bg > "$LOGS_DIR/lore.log" 2>&1 &
    echo $! > "$LOGS_DIR/lore.pid"

    # Wait briefly so services can fail fast (bad config, port conflict)
    sleep 2
    for (( _i=0; _i<${#PORTS_NAMES[@]}; _i++ )); do
      name="${PORTS_NAMES[$_i]}" port="${PORTS_VALUES[$_i]}"
      if lsof -ti ":$port" >/dev/null 2>&1; then
        echo "  ☑  $name is up on :$port"
      else
        echo "  ⚠  $name NOT running (check logs/$name.log)"
      fi
    done

    echo ""
    echo "All services running. Logs in $LOGS_DIR/"
    echo "  Follow:  ./scripts/proxy-stack.sh logs"
    echo "  Stop:    ./scripts/proxy-stack.sh stop"
    echo "  or hit Ctrl+C to stop everything."
    echo ""

    # Wait indefinitely — trap handles cleanup
    wait
    ;;
esac
