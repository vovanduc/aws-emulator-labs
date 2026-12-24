#!/usr/bin/env bash
# Delete everything deploy.sh created, also after a deploy that stopped halfway. Missing resources are skipped.
# Usage: source ../emulator/env.sh PORT && ./destroy.sh
set -uo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
try() { "$@" >/dev/null 2>&1 && echo "deleted: $*" | cut -c1-110 || echo "skipped: $*" | cut -c1-110; }

for id in $(aws apigatewayv2 get-apis --query "Items[?Name=='wh-api'].ApiId" --output text 2>/dev/null); do
  try aws apigatewayv2 delete-api --api-id "$id"
done
for uuid in $(aws lambda list-event-source-mappings --function-name wh-worker --query 'EventSourceMappings[].UUID' --output text 2>/dev/null); do
  try aws lambda delete-event-source-mapping --uuid "$uuid"
done
for f in wh-receiver wh-worker; do
  try aws lambda delete-function --function-name "$f"
  try aws logs delete-log-group --log-group-name "/aws/lambda/$f"
done
for q in wh-payments wh-payments-dlq; do
  URL=$(aws sqs get-queue-url --queue-name "$q" --query QueueUrl --output text 2>/dev/null) && try aws sqs delete-queue --queue-url "$URL"
done
for t in wh-orders wh-points wh-runs; do try aws dynamodb delete-table --table-name "$t"; done
for r in wh-receiver-role wh-worker-role; do
  try aws iam delete-role-policy --role-name "$r" --policy-name inline
  try aws iam delete-role --role-name "$r"
done
rm -rf build .api-url .webhook-secret
