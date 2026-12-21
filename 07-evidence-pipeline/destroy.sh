#!/usr/bin/env bash
# Delete everything deploy.sh created. Safe to run twice: missing resources are skipped.
# Evidence clips are locked until their retention ends, so the bucket is emptied last and this script waits
# (up to DESTROY_WAIT_SECONDS, default 300) for the retention to expire before it deletes versions and delete markers.
# Usage: source ../emulator/env.sh PORT && ./destroy.sh
set -uo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGION=${AWS_REGION:-us-east-1}
BUCKET="evidence-$ACCOUNT"
try() { "$@" >/dev/null 2>&1 && echo "deleted: $*" | cut -c1-110 || echo "skipped: $*" | cut -c1-110; }

for f in dwell-engine review-starter; do
  for uuid in $(aws lambda list-event-source-mappings --function-name "$f" --query 'EventSourceMappings[].UUID' --output text 2>/dev/null); do
    try aws lambda delete-event-source-mapping --uuid "$uuid"
  done
done
for f in dwell-engine review-starter settle-event; do try aws lambda delete-function --function-name "$f"; done
try aws kinesis delete-stream --stream-name detections
SM_ARN="arn:aws:states:$REGION:$ACCOUNT:stateMachine:verify-event"
for ex in $(aws stepfunctions list-executions --state-machine-arn "$SM_ARN" --status-filter RUNNING --query 'executions[].executionArn' --output text 2>/dev/null); do
  try aws stepfunctions stop-execution --execution-arn "$ex"
done
try aws stepfunctions delete-state-machine --state-machine-arn "$SM_ARN"
URL=$(aws sqs get-queue-url --queue-name review-queue --query QueueUrl --output text 2>/dev/null) && try aws sqs delete-queue --queue-url "$URL"
for t in dwell-state operational-events; do try aws dynamodb delete-table --table-name "$t"; done
for r in dwell-engine-role review-starter-role settle-event-role verify-event-role; do
  try aws iam delete-role-policy --role-name "$r" --policy-name inline
  try aws iam delete-role --role-name "$r"
done

# the bucket: every version and delete marker has to go before the bucket can
if aws s3api head-bucket --bucket "$BUCKET" >/dev/null 2>&1; then
  deadline=$((SECONDS + ${DESTROY_WAIT_SECONDS:-300}))
  while :; do
    # one "key<TAB>versionId" line per object version and delete marker
    list=$(aws s3api list-object-versions --bucket "$BUCKET" --output json \
      | jq -r '[(.Versions // [])[], (.DeleteMarkers // [])[]] | .[] | "\(.Key)\t\(.VersionId)"')
    [ -z "$list" ] && break
    locked=0
    while IFS=$'\t' read -r key vid; do
      aws s3api delete-object --bucket "$BUCKET" --key "$key" --version-id "$vid" >/dev/null 2>&1 \
        && echo "deleted: $key#$vid" || locked=$((locked + 1))
    done <<< "$list"
    [ "$locked" -eq 0 ] && continue
    [ "$SECONDS" -lt "$deadline" ] || { echo "gave up: $locked versions are still under retention" >&2; exit 1; }
    echo "waiting: $locked versions are still under retention"
    sleep 10
  done
  try aws s3api delete-bucket --bucket "$BUCKET"
fi
rm -rf build
