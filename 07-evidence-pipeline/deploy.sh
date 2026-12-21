#!/usr/bin/env bash
# Deploy the evidence pipeline to the emulator (or to a real account).
# Usage: source ../emulator/env.sh PORT && ./deploy.sh
set -euo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"

ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGION=${AWS_REGION:-us-east-1}
BUCKET="evidence-$ACCOUNT"
ARN="arn:aws:%s:$REGION:$ACCOUNT:%s"          # printf template: service, resource
role_arn() { printf "arn:aws:iam::$ACCOUNT:role/%s" "$1"; }
fn_arn()   { printf "$ARN" lambda "function:$1"; }
rm -rf build && mkdir build

# make_role NAME TRUSTED_SERVICE  (reads the policy statements, one JSON object per line, from stdin)
make_role() {
  aws iam create-role --role-name "$1" --assume-role-policy-document \
    "$(jq -nc --arg s "$2" '{Version:"2012-10-17",Statement:[{Effect:"Allow",Principal:{Service:$s},Action:"sts:AssumeRole"}]}')" >/dev/null
  aws iam put-role-policy --role-name "$1" --policy-name inline \
    --policy-document "$(jq -sc '{Version:"2012-10-17",Statement:.}')"
}
# allow "ACTION ACTION" "ARN ARN"  ->  one policy statement
allow() { jq -nc --arg a "$1" --arg r "$2" '{Effect:"Allow",Action:($a|split(" ")),Resource:($r|split(" "))}'; }
# wait_for WHAT SECONDS COMMAND...  polls with a deadline, never a fixed sleep
wait_for() {
  local what=$1 deadline=$((SECONDS + $2)); shift 2
  until "$@" >/dev/null 2>&1; do
    [ "$SECONDS" -lt "$deadline" ] || { echo "timed out waiting for $what" >&2; exit 1; }
    sleep 1
  done
  echo "ready: $what"
}
mapping_enabled() { [ "$(aws lambda list-event-source-mappings --function-name "$1" --query 'EventSourceMappings[0].State' --output text)" = Enabled ]; }
ddb_stream_enabled() { [ "$(aws dynamodbstreams describe-stream --stream-arn "$1" --query StreamDescription.StreamStatus --output text)" = ENABLED ]; }
kinesis_active() { [ "$(aws kinesis describe-stream-summary --stream-name detections --query StreamDescriptionSummary.StreamStatus --output text)" = ACTIVE ]; }

STATE_ARN=$(printf "$ARN" dynamodb table/dwell-state)
EVENTS_ARN=$(printf "$ARN" dynamodb table/operational-events)
STREAM_ARN=$(printf "$ARN" kinesis stream/detections)
SM_ARN=$(printf "$ARN" states stateMachine:verify-event)
QUEUE_ARN=$(printf "$ARN" sqs review-queue)
LOGS="logs:CreateLogGroup logs:CreateLogStream logs:PutLogEvents"

echo "== 1. IAM roles"
{ allow "$LOGS" "*"
  allow "dynamodb:GetItem dynamodb:PutItem dynamodb:DeleteItem dynamodb:UpdateItem" "$STATE_ARN $EVENTS_ARN"
  allow "kinesis:GetRecords kinesis:GetShardIterator kinesis:DescribeStream kinesis:DescribeStreamSummary kinesis:ListShards kinesis:ListStreams" "*"; } \
  | make_role dwell-engine-role lambda.amazonaws.com
{ allow "$LOGS" "*"
  allow "dynamodb:DescribeStream dynamodb:GetRecords dynamodb:GetShardIterator dynamodb:ListStreams" "*"
  allow "states:StartExecution" "$SM_ARN"; } | make_role review-starter-role lambda.amazonaws.com
{ allow "$LOGS" "*"
  allow "dynamodb:UpdateItem" "$EVENTS_ARN"; } | make_role settle-event-role lambda.amazonaws.com
{ allow "sqs:SendMessage" "$QUEUE_ARN"
  allow "lambda:InvokeFunction" "$(fn_arn settle-event)"
  allow "dynamodb:UpdateItem" "$EVENTS_ARN"; } | make_role verify-event-role states.amazonaws.com

echo "== 2. DynamoDB: dwell-state, operational-events (with a stream of new rows)"
aws dynamodb create-table --table-name dwell-state --billing-mode PAY_PER_REQUEST \
  --attribute-definitions AttributeName=resource,AttributeType=S --key-schema AttributeName=resource,KeyType=HASH \
  --query TableDescription.TableStatus --output text
aws dynamodb create-table --table-name operational-events --billing-mode PAY_PER_REQUEST \
  --attribute-definitions AttributeName=event_id,AttributeType=S --key-schema AttributeName=event_id,KeyType=HASH \
  --stream-specification StreamEnabled=true,StreamViewType=NEW_IMAGE --query TableDescription.TableStatus --output text
aws dynamodb wait table-exists --table-name dwell-state
aws dynamodb wait table-exists --table-name operational-events
EVENTS_STREAM=$(aws dynamodb describe-table --table-name operational-events --query Table.LatestStreamArn --output text)
wait_for "events stream ENABLED" 60 ddb_stream_enabled "$EVENTS_STREAM"

echo "== 3. S3 bucket $BUCKET with Object Lock (retention is set per object by the camera)"
aws s3api create-bucket --bucket "$BUCKET" --object-lock-enabled-for-bucket --query Location --output text

echo "== 4. SQS review-queue"
QUEUE_URL=$(aws sqs create-queue --queue-name review-queue --query QueueUrl --output text)
echo "$QUEUE_URL"

echo "== 5. Lambda functions (python3.12)"
make_fn() { # NAME FILE ROLE ENV
  (cd src && zip -q "../build/$1.zip" "$2.py")
  aws lambda create-function --function-name "$1" --runtime python3.12 --handler "$2.handler" \
    --role "$(role_arn "$3")" --zip-file "fileb://build/$1.zip" --timeout 30 \
    --environment "$4" --query FunctionArn --output text
}
make_fn dwell-engine dwell_engine dwell-engine-role "Variables={DWELL_SECONDS=${DWELL_SECONDS:-600},MAX_GAP_SECONDS=${MAX_GAP_SECONDS:-120}}"
make_fn review-starter review_starter review-starter-role "Variables={STATE_MACHINE_ARN=$SM_ARN}"
make_fn settle-event settle_event settle-event-role "Variables={HOURLY_RATE_VND=${HOURLY_RATE_VND:-80000}}"
for f in dwell-engine review-starter settle-event; do aws lambda wait function-active-v2 --function-name "$f"; done

echo "== 6. Step Functions state machine verify-event (STANDARD)"
sed "s|__REGION__|$REGION|g; s|__ACCOUNT__|$ACCOUNT|g; s|__QUEUE_URL__|$QUEUE_URL|g" statemachine.asl.json > build/statemachine.json
aws stepfunctions create-state-machine --name verify-event --type STANDARD \
  --role-arn "$(role_arn verify-event-role)" --definition file://build/statemachine.json \
  --query stateMachineArn --output text

echo "== 7. Kinesis stream detections (1 shard)"
aws kinesis create-stream --stream-name detections --shard-count 1
wait_for "stream detections ACTIVE" 60 kinesis_active

echo "== 8. Event source mappings (both read from TRIM_HORIZON)"
aws lambda create-event-source-mapping --function-name dwell-engine --event-source-arn "$STREAM_ARN" \
  --starting-position TRIM_HORIZON --batch-size 100 --query UUID --output text
# only new rows (INSERT) start a review; the later status update is a MODIFY
aws lambda create-event-source-mapping --function-name review-starter --event-source-arn "$EVENTS_STREAM" \
  --starting-position TRIM_HORIZON --batch-size 10 \
  --filter-criteria '{"Filters":[{"Pattern":"{\"eventName\":[\"INSERT\"]}"}]}' --query UUID --output text
wait_for "dwell-engine mapping Enabled" 60 mapping_enabled dwell-engine
wait_for "review-starter mapping Enabled" 60 mapping_enabled review-starter

echo
echo "Done. Send observations: .venv/bin/python 07-evidence-pipeline/camera_sim.py idle-hour"
