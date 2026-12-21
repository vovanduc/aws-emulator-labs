#!/usr/bin/env bash
# Start, use, stop and restart a throwaway emulator on PORT to show what survives a stop.
# Usage: 01-getting-started/lifecycle.sh PORT   (pick a port no other emulator uses)
set -euo pipefail
PORT="${1:?usage: lifecycle.sh PORT}"
HERE="$(cd "$(dirname "$0")" && pwd)"
LOG="/tmp/emu-lifecycle-$PORT.log"
run() { printf '\n$ %s\n' "$*"; "$@"; }
start() { nohup "$HERE/../emulator/start.sh" "$PORT" > "$LOG" 2>&1 & source "$HERE/../emulator/env.sh" "$PORT"; }

echo "## start"
start
run ls "$HOME/.aws/emulator/$PORT"
run aws s3 mb "s3://lifecycle-demo"
run aws s3 ls
echo; echo "## stop (SIGTERM from docker stop)"
run docker stop "aws-emulator-$PORT"
printf '\n$ ls %s\n' "$HOME/.aws/emulator/$PORT"; ls "$HOME/.aws/emulator/$PORT" 2>&1 || true
echo; echo "## start again: state is gone, keys and certificate are new"
start
run aws s3 ls
printf '\n(bucket count after restart: %s)\n' "$(aws s3api list-buckets --query 'length(Buckets)')"
run docker stop "aws-emulator-$PORT"
