#!/usr/bin/env bash
# Print how the emulator behaves at the points the README relies on. Needs the lab deployed; takes about a minute.
# Creates its own wh-bc-* resources and removes them.
# Usage: source ../emulator/env.sh PORT && ./behavior-checks.sh
set -uo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
step() { printf '\n== %s\n' "$1"; }
show() { echo "\$ $*"; "$@" 2>&1 | cut -c1-260; }       # print the command, then its output (errors included)
qurl() { aws sqs get-queue-url --queue-name "$1" --query QueueUrl --output text; }
qarn() { aws sqs get-queue-attributes --queue-url "$1" --attribute-names QueueArn --query Attributes.QueueArn --output text; }
cleanup() {
  for u in $(aws lambda list-event-source-mappings --function-name wh-worker \
      --query "EventSourceMappings[?ends_with(EventSourceArn, 'wh-bc-short')].UUID" --output text 2>/dev/null); do
    aws lambda delete-event-source-mapping --uuid "$u" >/dev/null 2>&1
  done
  for q in wh-bc-short wh-bc-src wh-bc-dlq; do aws sqs delete-queue --queue-url "$(qurl $q 2>/dev/null)" >/dev/null 2>&1; done
}
trap cleanup EXIT
cleanup

step "1. Mapping a 3 s function to a queue with a 2 s visibility timeout"
SHORT=$(aws sqs create-queue --queue-name wh-bc-short --attributes VisibilityTimeout=2 --query QueueUrl --output text)
show aws lambda get-function-configuration --function-name wh-worker --query Timeout
show aws lambda create-event-source-mapping --function-name wh-worker --event-source-arn "$(qarn "$SHORT")" --query State --output text

step "2. FunctionResponseTypes changes through update-event-source-mapping"
UUID=$(aws lambda list-event-source-mappings --function-name wh-worker \
  --query "EventSourceMappings[?ends_with(EventSourceArn, ':wh-payments')].UUID | [0]" --output text)
enabled() { local d=$((SECONDS + 60)); until [ "$(aws lambda get-event-source-mapping --uuid "$UUID" --query State --output text)" = Enabled ]; do
  [ $SECONDS -lt $d ] || { echo "timed out: mapping not Enabled" >&2; exit 1; }; sleep 1; done; }
show aws lambda update-event-source-mapping --uuid "$UUID" --function-response-types '[]' --query FunctionResponseTypes --output json; enabled
show aws lambda get-event-source-mapping --uuid "$UUID" --query FunctionResponseTypes --output json
show aws lambda update-event-source-mapping --uuid "$UUID" --function-response-types ReportBatchItemFailures --query FunctionResponseTypes --output json; enabled
show aws lambda get-event-source-mapping --uuid "$UUID" --query FunctionResponseTypes --output json
echo "(that the change takes effect is what scenarios.sh shows: the same bad message in both settings)"

step "3 and 4. Overlapping runs: 20 messages through a mapping, then one payment sent 20 times at once"
../.venv/bin/python -u observe.py

step "5. Moving messages from a DLQ back with start-message-move-task"
DLQ=$(aws sqs create-queue --queue-name wh-bc-dlq --query QueueUrl --output text)
SRC=$(aws sqs create-queue --queue-name wh-bc-src --attributes "$(jq -nc --arg d "$(qarn "$DLQ")" \
  '{VisibilityTimeout:"0",RedrivePolicy:({deadLetterTargetArn:$d,maxReceiveCount:"1"}|tojson)}')" --query QueueUrl --output text)
aws sqs send-message --queue-url "$SRC" --message-body redrive-me >/dev/null
take() { aws sqs receive-message --queue-url "$1" --wait-time-seconds 2 --query 'Messages[].Body' --output json; }
show take "$SRC"      # first receive
show take "$SRC"      # second receive moves it to the DLQ instead of returning it
show aws sqs start-message-move-task --source-arn "$(qarn "$DLQ")"
moved() { local d=$((SECONDS + 30)); until [ "$(aws sqs list-message-move-tasks --source-arn "$(qarn "$DLQ")" --query 'Results[0].Status' --output text)" = COMPLETED ]; do
  [ $SECONDS -lt $d ] || { echo "timed out: move task not COMPLETED" >&2; return 1; }; sleep 1; done; }
moved
show aws sqs list-message-move-tasks --source-arn "$(qarn "$DLQ")" --query 'Results[].{status:Status,moved:ApproximateNumberOfMessagesMoved}' --output json
show take "$SRC"
