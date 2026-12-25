#!/usr/bin/env bash
set -euo pipefail
set -m

BACKEND_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_DIR="$BACKEND_DIR/logs"
PID_DIR="$LOG_DIR/pids"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-120}"
INFRA_TIMEOUT="${INFRA_TIMEOUT:-120}"
WITH_FRONTEND=0

# Export .env (MYSQL_PORT etc.) for docker compose interpolation and all services
if [ -f "$BACKEND_DIR/.env" ]; then
  set -a
  # shellcheck disable=SC1091
  . "$BACKEND_DIR/.env"
  set +a
fi
MYSQL_PORT="${MYSQL_PORT:-3307}"

usage() {
  echo "Usage: ./start-all.sh [--frontend]"
  echo "  --frontend   also start the Next.js dev server (web-view, port 3000)"
  echo "  Logs: logs/<service>.log   PIDs: logs/pids/"
  echo "  Stop with: ./stop-all.sh"
}

for arg in "$@"; do
  case "$arg" in
    --frontend) WITH_FRONTEND=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $arg"; usage; exit 1 ;;
  esac
done

APP_PORTS=(8100 8101 8102 8103 8104 8105 9000)
FRONTEND_PORT=3000

port_open() {
  (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null && exec 3>&- 3<&- && return 0
  return 1
}

wait_for_port() {
  local port=$1 timeout=$2 waited=0
  while (( waited < timeout )); do
    port_open "$port" && return 0
    sleep 2; waited=$((waited + 2))
  done
  return 1
}

preflight() {
  local busy=()
  for port in "${APP_PORTS[@]}"; do
    port_open "$port" && busy+=("$port")
  done
  if (( WITH_FRONTEND )) && port_open "$FRONTEND_PORT"; then
    busy+=("$FRONTEND_PORT")
  fi
  if (( ${#busy[@]} > 0 )); then
    echo "ERROR: port(s) already in use: ${busy[*]}"
    echo "Something is already running — try ./stop-all.sh first."
    exit 1
  fi
  if ! command -v docker >/dev/null 2>&1; then
    echo "ERROR: docker not found. Start Docker Desktop (WSL integration) first."
    exit 1
  fi
}

# Docker's port-forwarder accepts connections before the container's mysqld is
# ready (EOF during JDBC handshake), so gate on the container healthcheck instead.
wait_for_mysql_healthy() {
  local timeout=$1 waited=0 status
  while (( waited < timeout )); do
    status=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}nohealth{{end}}' mysql 2>/dev/null || echo missing)
    case "$status" in
      healthy) return 0 ;;
      dead|exited)
        echo "ERROR: mysql container is $status. Last logs:"
        docker logs --tail 30 mysql 2>&1 || true
        return 1 ;;
    esac
    echo -n "."
    sleep 2; waited=$((waited + 2))
  done
  echo "ERROR: mysql not healthy after ${timeout}s (status: ${status}). Last logs:"
  docker logs --tail 30 mysql 2>&1 || true
  return 1
}

start_infra() {
  echo "==> Starting infrastructure (MySQL, Kafka, InfluxDB, Mailpit)..."
  if ! docker compose -f "$BACKEND_DIR/docker-compose.yaml" up -d; then
    echo "ERROR: docker compose up failed."
    exit 1
  fi
  echo -n "    waiting for mysql health check (first run initializes the data dir)"
  if ! wait_for_mysql_healthy "$INFRA_TIMEOUT"; then
    echo ""
    exit 1
  fi
  echo " ok"
  local ports=(9094 8072 1025)
  for port in "${ports[@]}"; do
    if ! wait_for_port "$port" "$INFRA_TIMEOUT"; then
      echo "ERROR: infra port $port not up after ${INFRA_TIMEOUT}s."
      echo "Check: docker compose -f docker-compose.yaml ps"
      exit 1
    fi
  done
  echo "    infra ready ($MYSQL_PORT mysql, 9094 kafka, 8072 influx, 1025 smtp)"
}

start_service() {
  local name=$1
  echo "==> Starting $name..."
  (
    cd "$BACKEND_DIR/$name"
    exec ./mvnw -q spring-boot:run
  ) >"$LOG_DIR/$name.log" 2>&1 &
  echo $! >"$PID_DIR/$name.pid"
}

wait_for_start() {
  local name=$1 pattern=$2 timeout=${3:-$BOOT_TIMEOUT}
  local log="$LOG_DIR/$name.log" pid pidfile="$PID_DIR/$name.pid"
  local waited=0
  pid=$(cat "$pidfile")
  while (( waited < timeout )); do
    if grep -qE "APPLICATION FAILED TO START|BUILD FAILURE" "$log" 2>/dev/null; then
      echo "ERROR: $name failed to start. Last 25 log lines:"
      tail -25 "$log"
      return 1
    fi
    if grep -qE "$pattern" "$log" 2>/dev/null; then
      echo "    $name is up"
      return 0
    fi
    if ! kill -0 "$pid" 2>/dev/null; then
      echo "ERROR: $name process exited during startup. Last 25 log lines:"
      tail -25 "$log"
      return 1
    fi
    sleep 2; waited=$((waited + 2))
  done
  echo "ERROR: $name not up after ${timeout}s. Last 25 log lines:"
  tail -25 "$log"
  return 1
}

rollback() {
  echo "==> Startup failed — stopping already-started services..."
  "$BACKEND_DIR/stop-all.sh" --quiet || true
  exit 1
}

start_frontend() {
  echo "==> Starting web-view (Next.js)..."
  if [ ! -d "$BACKEND_DIR/../web-view/node_modules" ]; then
    echo "ERROR: web-view/node_modules missing — run: cd web-view && npm install"
    exit 1
  fi
  (
    cd "$BACKEND_DIR/../web-view"
    exec npm run dev
  ) >"$LOG_DIR/web-view.log" 2>&1 &
  echo $! >"$PID_DIR/web-view.pid"
  if ! wait_for_port "$FRONTEND_PORT" 90; then
    echo "ERROR: Next.js not listening on $FRONTEND_PORT. Last 25 log lines:"
    tail -25 "$LOG_DIR/web-view.log"
    rollback
  fi
  echo "    web-view is up"
}

preflight
mkdir -p "$PID_DIR"
: >"$LOG_DIR/.keep"

start_infra

start_service user-service
wait_for_start user-service "Started .*Application" || rollback

for svc in device-service alert-service usage-service; do
  start_service "$svc"
done
for svc in device-service alert-service usage-service; do
  wait_for_start "$svc" "Started .*Application" || rollback
done

start_service ingestion-service
start_service api-gateway
start_service insight-service
for svc in ingestion-service api-gateway insight-service; do
  wait_for_start "$svc" "Started .*Application" || rollback
done

echo -n "==> Waiting for demo data seeder..."
seed_done=0
waited=0
while (( waited < 60 )); do
  if grep -qE "Demo data seed complete\.|Demo seeding is disabled" "$LOG_DIR/ingestion-service.log" 2>/dev/null; then
    seed_done=1
    break
  fi
  sleep 2; waited=$((waited + 2)); echo -n "."
done
if (( seed_done )); then
  echo " done"
else
  echo " (still running — seed runs once at boot; check logs/ingestion-service.log)"
fi

if (( WITH_FRONTEND )); then
  start_frontend
fi

echo ""
echo "All services started."
echo ""
echo "  Frontend     http://localhost:3000 $([ $WITH_FRONTEND -eq 1 ] || echo '(not started — use --frontend)')"
echo "  API Gateway  http://localhost:9000  (health: /actuator/health)"
echo "  user 8100 | device 8101 | alert 8102 | usage 8103 | ingestion 8104 | insight 8105"
echo "  Kafka UI     http://localhost:8070"
echo "  Mailpit      http://localhost:8025"
echo "  InfluxDB     http://localhost:8072"
echo ""
echo "  Logs:    tail -f logs/<service>.log"
echo "  Stop:    ./stop-all.sh          (add --infra to also stop docker)"
