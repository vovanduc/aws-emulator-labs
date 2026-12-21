#!/usr/bin/env bash
# First smoke test against a running AWS Emulator: sts, s3, presigned URL, dynamodb.
# Usage: 01-getting-started/smoke.sh [PORT]   (emulator must already run on PORT, default 9297)
set -euo pipefail
PORT="${1:-9297}"
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/../emulator/env.sh" "$PORT"

SUFFIX="$(date +%s)"
BUCKET="smoke-$SUFFIX"
TABLE="smoke-$SUFFIX"
TMP="$(mktemp -d)"
cleanup() {  # remove only what this script created, also after a failure
  aws s3 rm "s3://$BUCKET/hello.txt" >/dev/null 2>&1 || true
  aws s3 rb "s3://$BUCKET" >/dev/null 2>&1 || true
  aws dynamodb delete-table --table-name "$TABLE" >/dev/null 2>&1 || true
  rm -rf "$TMP"
}
trap cleanup EXIT
cd "$TMP"
run() { printf '\n$ %s\n' "$*"; "$@"; }

echo "endpoint: $AWS_ENDPOINT_URL"
run curl -s --cacert "$AWS_CA_BUNDLE" "$AWS_ENDPOINT_URL/__admin/health"; echo
run aws sts get-caller-identity

echo "hello from the emulator" > hello.txt
run aws s3 mb "s3://$BUCKET"
run aws s3 cp hello.txt "s3://$BUCKET/hello.txt"
run aws s3 ls "s3://$BUCKET/"

URL="$(aws s3 presign "s3://$BUCKET/hello.txt" --expires-in 60)"
printf '\n$ aws s3 presign s3://%s/hello.txt --expires-in 60\n%s\n' "$BUCKET" "${URL%%\?*}?<signature omitted>"
printf '\n$ curl --cacert "$AWS_CA_BUNDLE" "<presigned url>"\n'
BODY="$(curl -sS --cacert "$AWS_CA_BUNDLE" "$URL")"
echo "$BODY"
[ "$BODY" = "hello from the emulator" ] || { echo "presigned fetch returned the wrong body" >&2; exit 1; }

run aws dynamodb create-table --table-name "$TABLE" \
  --attribute-definitions AttributeName=id,AttributeType=S \
  --key-schema AttributeName=id,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST \
  --query 'TableDescription.[TableName,TableStatus]' --output text
run aws dynamodb wait table-exists --table-name "$TABLE"  # put-item on a CREATING table fails
run aws dynamodb put-item --table-name "$TABLE" \
  --item '{"id": {"S": "item-1"}, "msg": {"S": "hello from dynamodb"}}'
run aws dynamodb get-item --table-name "$TABLE" --key '{"id": {"S": "item-1"}}'

# Remove what this script created (cleanup() repeats this if the script fails earlier).
run aws s3 rm "s3://$BUCKET/hello.txt"
run aws s3 rb "s3://$BUCKET"
run aws dynamodb delete-table --table-name "$TABLE" --query 'TableDescription.TableStatus' --output text
echo; echo "SMOKE OK"
