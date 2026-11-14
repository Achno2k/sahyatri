#!/bin/bash
# Local dev runner for Sahyatri: database, API and app.
# Usage: scripts/dev.sh <up|db|api|app|down|status|logs>   (or the make targets)
#
# Env:
#   PLATFORM   ios (default) | android   which simulator the app runs on
#   API_PORT   default 8081
#   BACKEND_DIR, APP_DIR   override where backend/ and app/ live
set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
pick() { for d in "$@"; do [ -d "$d" ] && { (cd "$d" && pwd); return; }; done; }
# backend/ and app/ sit in this repo once merged; until then they are in sibling worktrees.
BACKEND_DIR=${BACKEND_DIR:-$(pick "$root/backend" "$root/../sahyatri-be-core/backend")}
APP_DIR=${APP_DIR:-$(pick "$root/app" "$root/../sahyatri-fe-core/app")}
PLATFORM=${PLATFORM:-ios}
API_PORT=${API_PORT:-8081}
RUN_DIR="$root/.run"
DB_CONTAINER=sahyatri-db

say()  { printf '\033[1m==> %s\033[0m\n' "$*"; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }
need() { [ -n "$2" ] || die "$1 not found. Set $1=<path>."; }
api_ok() { curl -fs -m 2 "http://localhost:$API_PORT/healthz" >/dev/null 2>&1; }

db_up() {
  need BACKEND_DIR "$BACKEND_DIR"
  if ! docker info >/dev/null 2>&1; then
    say "Starting Docker Desktop"
    open -a Docker || die "could not start Docker Desktop"
    for _ in $(seq 1 60); do docker info >/dev/null 2>&1 && break; sleep 2; done
    docker info >/dev/null 2>&1 || die "Docker did not come up in 2 minutes"
  fi
  say "Database ($DB_CONTAINER on :54329)"
  (cd "$BACKEND_DIR" && docker compose up -d) || die "docker compose up failed"
  for _ in $(seq 1 30); do
    docker exec "$DB_CONTAINER" pg_isready -U sahyatri >/dev/null 2>&1 && return 0
    sleep 1
  done
  die "database did not become ready"
}

env_file() {
  [ -f "$BACKEND_DIR/.env" ] && return 0
  say "Creating backend/.env from .env.example with generated dev secrets"
  sed -e "s|^JWT_SECRET=.*|JWT_SECRET=$(openssl rand -hex 32)|" \
      -e "s|^OTP_HMAC_KEY=.*|OTP_HMAC_KEY=$(openssl rand -hex 32)|" \
      "$BACKEND_DIR/.env.example" > "$BACKEND_DIR/.env"
}

api_up() {
  need BACKEND_DIR "$BACKEND_DIR"
  if api_ok; then say "API already running on :$API_PORT, reusing it"; return 0; fi
  if lsof -ti "tcp:$API_PORT" >/dev/null 2>&1; then
    die "port $API_PORT is taken by something that is not the API. Use API_PORT=<other>."
  fi
  db_up
  env_file
  say "Migrations"
  (cd "$BACKEND_DIR" && make migrate-up) || die "migrations failed"
  mkdir -p "$RUN_DIR"
  say "API on :$API_PORT (log: .run/api.log)"
  (cd "$BACKEND_DIR" && HTTP_ADDR=":$API_PORT" nohup make run HTTP_ADDR=":$API_PORT" > "$RUN_DIR/api.log" 2>&1 &)
  for _ in $(seq 1 90); do api_ok && { say "API is up"; return 0; }; sleep 1; done
  tail -20 "$RUN_DIR/api.log" >&2
  die "API did not answer /healthz in 90 s"
}

app_up() {
  need APP_DIR "$APP_DIR"
  local device url
  case $PLATFORM in
    ios)
      device=$(xcrun simctl list devices booted | grep -oE '[0-9A-F]{8}-[0-9A-F-]{27}' | head -1)
      if [ -z "$device" ]; then
        say "Booting an iPhone simulator"
        device=$(xcrun simctl list devices available | grep -E '^ +iPhone' | grep -oE '[0-9A-F]{8}-[0-9A-F-]{27}' | head -1)
        [ -n "$device" ] || die "no iPhone simulator installed"
        xcrun simctl boot "$device" || die "could not boot the simulator"
      fi
      open -a Simulator
      url="http://localhost:$API_PORT/v1" ;;
    android)
      local adb=${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb
      command -v adb >/dev/null 2>&1 && adb=adb
      device=$("$adb" devices | awk '/^emulator-/ {print $1; exit}')
      if [ -z "$device" ]; then
        say "Starting an Android emulator"
        local avd; avd=$(flutter emulators 2>/dev/null | awk -F' *• *' '/android/ {print $1; exit}' | tr -d ' ')
        [ -n "$avd" ] || die "no Android emulator found (flutter emulators)"
        flutter emulators --launch "$avd" >/dev/null 2>&1
        for _ in $(seq 1 90); do
          device=$("$adb" devices | awk '/^emulator-.*device$/ {print $1; exit}')
          [ -n "$device" ] && break; sleep 2
        done
        [ -n "$device" ] || die "emulator did not come up"
      fi
      url="http://10.0.2.2:$API_PORT/v1" ;;   # the emulator reaches the Mac at 10.0.2.2
    *) die "PLATFORM must be ios or android" ;;
  esac
  say "App on $PLATFORM ($device) -> $url"
  echo "    Sign in with any phone number and OTP 123456."
  cd "$APP_DIR" && flutter pub get >/dev/null && exec flutter run -d "$device" --dart-define="API_BASE_URL=$url"
}

down() {
  local pids; pids=$(lsof -ti "tcp:$API_PORT" 2>/dev/null)
  if [ -n "$pids" ]; then say "Stopping API on :$API_PORT"; kill $pids 2>/dev/null; fi
  if [ -n "$BACKEND_DIR" ] && docker info >/dev/null 2>&1; then
    say "Stopping database (data is kept)"; (cd "$BACKEND_DIR" && docker compose stop)
  fi
}

status() {
  echo "backend: ${BACKEND_DIR:-not found}"
  echo "app:     ${APP_DIR:-not found}"
  if docker exec "$DB_CONTAINER" pg_isready -U sahyatri >/dev/null 2>&1; then echo "db:      up (:54329)"; else echo "db:      down"; fi
  if api_ok; then echo "api:     up (:$API_PORT)"; else echo "api:     down"; fi
}

case ${1:-} in
  up)     api_up && app_up ;;
  db)     db_up ;;
  api)    api_up ;;
  app)    app_up ;;
  down)   down ;;
  status) status ;;
  logs)   tail -f "$RUN_DIR/api.log" ;;
  *)      sed -n '2,9p' "$0"; exit 1 ;;
esac
