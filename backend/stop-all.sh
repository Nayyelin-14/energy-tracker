#!/usr/bin/env bash
set -euo pipefail

BACKEND_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PID_DIR="$BACKEND_DIR/logs/pids"
STOP_INFRA=0
QUIET=0

for arg in "$@"; do
  case "$arg" in
    --infra) STOP_INFRA=1 ;;
    --quiet) QUIET=1 ;;
    -h|--help)
      echo "Usage: ./stop-all.sh [--infra] [--quiet]"
      echo "  --infra   also run docker compose down (stops MySQL/Kafka/Influx/Mailpit)"
      echo "  --quiet   no output (used by start-all.sh rollback)"
      exit 0 ;;
    *) echo "Unknown option: $arg"; exit 1 ;;
  esac
done

say() { (( QUIET )) || echo "$@"; }

stopped=0
names=()
pids=()
if [ -d "$PID_DIR" ]; then
  for pidfile in "$PID_DIR"/*.pid; do
    [ -e "$pidfile" ] || continue
    name=$(basename "$pidfile" .pid)
    pid=$(cat "$pidfile" 2>/dev/null) || { rm -f "$pidfile"; continue; }
    if kill -0 "$pid" 2>/dev/null; then
      say "==> Stopping $name (pid $pid)"
      kill -- "-$pid" 2>/dev/null || kill "$pid" 2>/dev/null || true
      stopped=$((stopped + 1))
      names+=("$name")
      pids+=("$pid")
    fi
    rm -f "$pidfile"
  done
fi

# Wait for the SIGTERMed process groups to release their ports (pidfiles are
# already gone at this point, so track the collected pids directly).
deadline=$((SECONDS + 15))
while (( SECONDS < deadline )); do
  alive=0
  for pid in "${pids[@]}"; do
    kill -0 "$pid" 2>/dev/null && alive=1
  done
  (( alive == 0 )) && break
  sleep 1
done

for i in "${!pids[@]}"; do
  pid=${pids[$i]}
  if kill -0 "$pid" 2>/dev/null; then
    say "    force-killing ${names[$i]} (pid $pid)"
    kill -9 -- "-$pid" 2>/dev/null || kill -9 "$pid" 2>/dev/null || true
  fi
done

(( stopped > 0 )) && say "Stopped $stopped process(es)." || say "No running services found."

if (( STOP_INFRA )); then
  say "==> Stopping infrastructure..."
  docker compose -f "$BACKEND_DIR/docker-compose.yaml" down
fi
