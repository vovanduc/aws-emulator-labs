#!/usr/bin/env bash
# Delete everything deploy.sh created. Safe to run twice: missing resources are skipped.
# Usage: source ../emulator/env.sh PORT && ./destroy.sh
set -uo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGION=${AWS_REGION:-us-east-1}
try() { "$@" >/dev/null 2>&1 && echo "deleted: $*" | cut -c1-110 || echo "skipped: $*" | cut -c1-110; }

API_ID=$(aws apigatewayv2 get-apis --query "Items[?Name=='orders-api'].ApiId | [0]" --output text 2>/dev/null)
[ -n "$API_ID" ] && [ "$API_ID" != None ] && try aws apigatewayv2 delete-api --api-id "$API_ID"
try aws pipes delete-pipe --name intake-to-workflow
try aws events remove-targets --rule order-placed --event-bus-name orders --ids intake
try aws events delete-rule --name order-placed --event-bus-name orders
try aws events delete-event-bus --name orders
try aws stepfunctions delete-state-machine --state-machine-arn "arn:aws:states:$REGION:$ACCOUNT:stateMachine:order-workflow"
for f in orders-api reserve-stock charge-payment; do try aws lambda delete-function --function-name "$f"; done
for sub in $(aws sns list-subscriptions-by-topic --topic-arn "arn:aws:sns:$REGION:$ACCOUNT:order-events" \
    --query 'Subscriptions[].SubscriptionArn' --output text 2>/dev/null); do try aws sns unsubscribe --subscription-arn "$sub"; done
try aws sns delete-topic --topic-arn "arn:aws:sns:$REGION:$ACCOUNT:order-events"
for q in order-email order-analytics order-intake; do
  URL=$(aws sqs get-queue-url --queue-name "$q" --query QueueUrl --output text 2>/dev/null) && try aws sqs delete-queue --queue-url "$URL"
done
try aws dynamodb delete-table --table-name orders
for r in orders-api-role workflow-lambda-role order-workflow-role intake-pipe-role; do
  try aws iam delete-role-policy --role-name "$r" --policy-name inline
  try aws iam delete-role --role-name "$r"
done
rm -rf build
