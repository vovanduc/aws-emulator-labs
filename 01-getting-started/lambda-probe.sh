#!/usr/bin/env bash
# What do the Lambda runtimes report inside the emulator? Observation only.
# Usage: 01-getting-started/lambda-probe.sh [PORT] [CONTAINER]
set -euo pipefail
PORT="${1:-9297}"; CONTAINER="${2:-aws-emulator-$PORT}"
HERE="$(cd "$(dirname "$0")" && pwd)"
source "$HERE/../emulator/env.sh" "$PORT"
run() { printf '\n$ %s\n' "$*"; "$@"; }
TMP="$(mktemp -d)"; cd "$TMP"
cat > index.py <<'PY'
import platform, sys
def handler(event, context):
    return {"version": sys.version.split()[0], "machine": platform.machine()}
PY
zip -q fn.zip index.py
NAME="probe-$(date +%s)"
cleanup() { aws lambda delete-function --function-name "$NAME" >/dev/null 2>&1 || true; rm -rf "$TMP"; }
trap cleanup EXIT

run uname -m
run docker exec "$CONTAINER" sh -c 'command -v python3 || echo "no python3 in the container"'
for RT in python3.12 python3.13; do
  run aws lambda create-function --function-name "$NAME" --runtime "$RT" --handler index.handler \
    --zip-file fileb://fn.zip --role arn:aws:iam::000000000000:role/any --query '[FunctionName,Runtime]' --output text
  run aws lambda wait function-active-v2 --function-name "$NAME"  # invoke fails while the state is Pending
  run aws lambda invoke --function-name "$NAME" --cli-binary-format raw-in-base64-out out.json --query StatusCode
  cat out.json; echo
  aws lambda delete-function --function-name "$NAME"
done
