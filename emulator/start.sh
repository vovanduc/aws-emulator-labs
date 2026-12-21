#!/usr/bin/env bash
# Start AWS Emulator in Docker on PORT (default 9297), with 20 extra ports for
# resource endpoints (API Gateway, Function URLs, ...). Ctrl+C stops it and drops all state.
# Usage: emulator/start.sh [PORT]
set -euo pipefail
PORT="${1:-9297}"
RANGE="$((PORT + 1))-$((PORT + 20))"
HERE="$(cd "$(dirname "$0")" && pwd)"

docker image inspect aws-emulator >/dev/null 2>&1 || docker build -t aws-emulator "$HERE"
mkdir -p "$HOME/.aws/emulator"

exec docker run --rm --name "aws-emulator-$PORT" --memory=2g --memory-swap=2g \
  -p "127.0.0.1:$PORT:$PORT" -p "127.0.0.1:$RANGE:$RANGE" \
  -e EMULATOR_LISTENER_PORT_RANGE="$RANGE" \
  -e HOME="$HOME" -v "$HOME/.aws/emulator:$HOME/.aws/emulator" \
  aws-emulator -p "$PORT" --telemetry off
