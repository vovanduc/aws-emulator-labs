#!/usr/bin/env bash
# Deploy the payment webhook lab to the emulator (or to a real account).
# Usage: source ../emulator/env.sh PORT && ./deploy.sh
set -euo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"

ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGION=${AWS_REGION:-us-east-1}
ARN="arn:aws:%s:$REGION:$ACCOUNT:%s"          # printf template: service, resource
rm -rf build && mkdir build

# make_role NAME  (reads the policy statements, one JSON object per line, from stdin)
make_role() {
  aws iam create-role --role-name "$1" --assume-role-policy-document \
    '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"lambda.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null
  aws iam put-role-policy --role-name "$1" --policy-name inline \
    --policy-document "$(jq -sc '{Version:"2012-10-17",Statement:.}')"
}
# allow "ACTION ACTION" "ARN"  ->  one policy statement
allow() { jq -nc --arg a "$1" --arg r "$2" '{Effect:"Allow",Action:($a|split(" ")),Resource:$r}'; }
# wait_for WHAT SECONDS COMMAND...  polls with a deadline, never a fixed sleep
wait_for() {
  local what=$1 deadline=$((SECONDS + $2)); shift 2
  until "$@" >/dev/null 2>&1; do
    [ "$SECONDS" -lt "$deadline" ] || { echo "timed out waiting for $what" >&2; exit 1; }
    sleep 1
  done
  echo "ready: $what"
}
mapping_enabled() { [ "$(aws lambda get-event-source-mapping --uuid "$1" --query State --output text)" = Enabled ]; }

QUEUE_ARN=$(printf "$ARN" sqs wh-payments)
LOGS="logs:CreateLogGroup logs:CreateLogStream logs:PutLogEvents"

echo "== 1. IAM roles"
{ allow "$LOGS" "*"
  allow "sqs:SendMessage" "$QUEUE_ARN"; } | make_role wh-receiver-role
{ allow "$LOGS" "*"
  allow "sqs:ReceiveMessage sqs:DeleteMessage sqs:GetQueueAttributes" "$QUEUE_ARN"
  allow "dynamodb:UpdateItem" "$(printf "$ARN" dynamodb table/wh-orders)"
  allow "dynamodb:GetItem dynamodb:PutItem dynamodb:UpdateItem" "$(printf "$ARN" dynamodb table/wh-points)"
  allow "dynamodb:PutItem dynamodb:Query" "$(printf "$ARN" dynamodb table/wh-runs)"; } | make_role wh-worker-role

echo "== 2. DynamoDB: wh-orders, wh-points, wh-runs"
make_table() { # NAME HASH_KEY [RANGE_KEY]
  aws dynamodb create-table --table-name "$1" --billing-mode PAY_PER_REQUEST \
    --attribute-definitions "AttributeName=$2,AttributeType=S" ${3:+"AttributeName=$3,AttributeType=S"} \
    --key-schema "AttributeName=$2,KeyType=HASH" ${3:+"AttributeName=$3,KeyType=RANGE"} \
    --query TableDescription.TableStatus --output text
  aws dynamodb wait table-exists --table-name "$1"
}
make_table wh-orders orderId
make_table wh-points customerId entryId
make_table wh-runs paymentId runId
while read -r order customer total; do
  aws dynamodb put-item --table-name wh-orders --item "$(jq -nc --arg o "$order" --arg c "$customer" --arg t "$total" \
    '{orderId:{S:$o},customerId:{S:$c},total:{N:$t},status:{S:"PENDING"}}')"
done <<'ORDERS'
o-1 c-1 250000
o-2 c-1 100000
o-3 c-1 120000
o-4 c-2 50000
o-5 c-2 50000
ORDERS

echo "== 3. SQS: wh-payments (visibility 19 s) -> wh-payments-dlq after 3 receives"
DLQ_URL=$(aws sqs create-queue --queue-name wh-payments-dlq --query QueueUrl --output text)
QUEUE_URL=$(aws sqs create-queue --queue-name wh-payments --attributes "$(jq -nc --arg d "$(printf "$ARN" sqs wh-payments-dlq)" \
  '{VisibilityTimeout:"19",RedrivePolicy:({deadLetterTargetArn:$d,maxReceiveCount:"3"}|tojson)}')" --query QueueUrl --output text)
echo "$QUEUE_URL"

echo "== 4. Lambda functions (python3.12)"
(umask 077 && openssl rand -hex 32 > .webhook-secret)
make_fn() { # NAME FILE ROLE TIMEOUT ENV
  (cd src && zip -q "../build/$1.zip" "$2.py")
  aws lambda create-function --function-name "$1" --runtime python3.12 --handler "$2.handler" \
    --role "arn:aws:iam::$ACCOUNT:role/$3" --zip-file "fileb://build/$1.zip" --timeout "$4" \
    --environment "$5" --query FunctionArn --output text
}
make_fn wh-receiver receiver wh-receiver-role 10 "$(jq -nc --arg q "$QUEUE_URL" --arg s "$(cat .webhook-secret)" '{Variables:{QUEUE_URL:$q,WEBHOOK_SECRET:$s}}')"
make_fn wh-worker worker wh-worker-role 3 '{"Variables":{"MODE":"fixed","RACE_BARRIER":"","CRASH_AFTER_PAID":""}}'
for f in wh-receiver wh-worker; do aws lambda wait function-active-v2 --function-name "$f"; done

echo "== 5. Event source mapping wh-payments -> wh-worker (batch 10, window 1 s, partial batch response)"
UUID=$(aws lambda create-event-source-mapping --function-name wh-worker --event-source-arn "$QUEUE_ARN" \
  --batch-size 10 --maximum-batching-window-in-seconds 1 --function-response-types ReportBatchItemFailures \
  --query UUID --output text)
wait_for "mapping Enabled" 60 mapping_enabled "$UUID"

echo "== 6. HTTP API wh-api"
API_ID=$(aws apigatewayv2 create-api --name wh-api --protocol-type HTTP --query ApiId --output text)
INT_ID=$(aws apigatewayv2 create-integration --api-id "$API_ID" --integration-type AWS_PROXY \
  --integration-uri "$(printf "$ARN" lambda function:wh-receiver)" --payload-format-version 2.0 --query IntegrationId --output text)
aws apigatewayv2 create-route --api-id "$API_ID" --route-key "POST /payments/webhook" --target "integrations/$INT_ID" --query RouteKey --output text
aws apigatewayv2 create-stage --api-id "$API_ID" --stage-name '$default' --auto-deploy --query StageName --output text
aws lambda add-permission --function-name wh-receiver --statement-id apigw --action lambda:InvokeFunction \
  --principal apigateway.amazonaws.com --source-arn "arn:aws:execute-api:$REGION:$ACCOUNT:$API_ID/*/*" --query Statement --output text >/dev/null
aws apigatewayv2 get-api --api-id "$API_ID" --query ApiEndpoint --output text > .api-url

echo
echo "Done. Webhook: $(cat .api-url)/payments/webhook"
