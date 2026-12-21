#!/usr/bin/env bash
# Delete everything deploy.sh created. Safe to run twice: missing resources are skipped.
# Usage: source ../emulator/env.sh PORT && ./destroy.sh
set -uo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGION=${AWS_REGION:-us-east-1}
try() { "$@" >/dev/null 2>&1 && echo "deleted: $*" | cut -c1-110 || echo "skipped: $*" | cut -c1-110; }

try aws iot delete-topic-rule --rule-name altitude_alert
try aws iot delete-topic-rule --rule-name track_position
try aws events remove-targets --rule geofence-events --ids alert
try aws events delete-rule --name geofence-events
try aws lambda delete-function --function-name geofence-alert
try aws location disassociate-tracker-consumer --tracker-name drone-fleet \
  --consumer-arn "arn:aws:geo:$REGION:$ACCOUNT:geofence-collection/no-fly-zones"
try aws location delete-tracker --tracker-name drone-fleet
try aws location batch-delete-geofence --collection-name no-fly-zones --geofence-ids DEMO-ZONE
try aws location delete-geofence-collection --collection-name no-fly-zones
for sub in $(aws sns list-subscriptions-by-topic --topic-arn "arn:aws:sns:$REGION:$ACCOUNT:drone-alerts" \
    --query 'Subscriptions[].SubscriptionArn' --output text 2>/dev/null); do try aws sns unsubscribe --subscription-arn "$sub"; done
try aws sns delete-topic --topic-arn "arn:aws:sns:$REGION:$ACCOUNT:drone-alerts"
for q in ops-inbox position-feed; do
  URL=$(aws sqs get-queue-url --queue-name "$q" --query QueueUrl --output text 2>/dev/null) && try aws sqs delete-queue --queue-url "$URL"
done
try aws dynamodb delete-table --table-name flight-incidents
for r in geofence-alert-role iot-rules-role; do
  for p in $(aws iam list-role-policies --role-name "$r" --query PolicyNames --output text 2>/dev/null); do try aws iam delete-role-policy --role-name "$r" --policy-name "$p"; done
  try aws iam delete-role --role-name "$r"
done
rm -rf build
