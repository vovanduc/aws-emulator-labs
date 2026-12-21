#!/usr/bin/env bash
# Reproduce the errors listed in the "Troubleshooting" part of the article.
# Usage: 01-getting-started/troubleshoot.sh [PORT]   (emulator must already run on PORT, default 9297)
set -uo pipefail   # no -e: every command here is expected to fail
PORT="${1:-9297}"
HERE="$(cd "$(dirname "$0")" && pwd)"
source "$HERE/../emulator/env.sh" "$PORT"
run() { printf '\n$ %s\n' "$*"; "$@" 2>&1; echo "[exit $?]"; }
TMP="$(mktemp -d)"; cd "$TMP"
TABLE="trouble-$(date +%s)"
FAKE_ID=NOTAREALKEY0123456789  # fake id, no real key

echo "## 1. put-item right after create-table"
aws dynamodb create-table --table-name "$TABLE" --attribute-definitions AttributeName=id,AttributeType=S \
  --key-schema AttributeName=id,KeyType=HASH --billing-mode PAY_PER_REQUEST \
  --query 'TableDescription.TableStatus' --output text
run aws dynamodb put-item --table-name "$TABLE" --item '{"id": {"S": "a"}}'
aws dynamodb wait table-exists --table-name "$TABLE"
run aws dynamodb put-item --table-name "$TABLE" --item '{"id": {"S": "a"}}'
aws dynamodb delete-table --table-name "$TABLE" --query 'TableDescription.TableStatus' --output text

echo; echo "## 2. Lambda function name with a dot"
echo 'def handler(e, c): return 1' > index.py && zip -q fn.zip index.py
run aws lambda create-function --function-name orders.api --runtime python3.12 \
  --handler index.handler --zip-file fileb://fn.zip --role arn:aws:iam::000000000000:role/any

echo; echo "## 3. Other credentials in the environment win over the emulator's file"
run env AWS_ACCESS_KEY_ID=$FAKE_ID AWS_SECRET_ACCESS_KEY=fake-secret-for-the-demo \
  aws sts get-caller-identity
run env AWS_ACCESS_KEY_ID=$FAKE_ID AWS_SECRET_ACCESS_KEY=fake-secret-for-the-demo \
  aws s3 ls

echo; echo "## 4. Port already in use"
run docker run --rm -p "127.0.0.1:$PORT:$PORT" aws-emulator -p "$PORT" --telemetry off

echo; echo "## 5. S3 with localhost instead of 127.0.0.1 (AWS CLI)"
run env AWS_ENDPOINT_URL="https://localhost:$PORT" aws s3 ls

echo; echo "## 6. Invoke right after create-function"
FN="trouble-$(date +%s)"
aws lambda create-function --function-name "$FN" --runtime python3.12 --handler index.handler \
  --zip-file fileb://fn.zip --role arn:aws:iam::000000000000:role/any --query State --output text
run aws lambda invoke --function-name "$FN" out.json
aws lambda wait function-active-v2 --function-name "$FN"
run aws lambda invoke --function-name "$FN" --query StatusCode out.json
aws lambda delete-function --function-name "$FN"
rm -rf "$TMP"
