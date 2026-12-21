#!/usr/bin/env bash
# Deploy the drone geofence lab to the emulator (or to a real account).
# Usage: source ../emulator/env.sh PORT && ./deploy.sh
set -euo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"

ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGION=${AWS_REGION:-us-east-1}
ARN="arn:aws:%s:$REGION:$ACCOUNT:%s"          # printf template: service, resource
role_arn() { printf "arn:aws:iam::$ACCOUNT:role/%s" "$1"; }
rm -rf build && mkdir build

# make_role NAME TRUSTED_SERVICE  (reads the policy statements, one JSON object per line, from stdin)
make_role() {
  aws iam create-role --role-name "$1" --assume-role-policy-document \
    "$(jq -nc --arg s "$2" '{Version:"2012-10-17",Statement:[{Effect:"Allow",Principal:{Service:$s},Action:"sts:AssumeRole"}]}')" >/dev/null
  aws iam put-role-policy --role-name "$1" --policy-name inline \
    --policy-document "$(jq -sc '{Version:"2012-10-17",Statement:.}')"
}
allow() { jq -nc --arg a "$1" --arg r "$2" '{Effect:"Allow",Action:($a|split(" ")),Resource:($r|split(" "))}'; }

TABLE_ARN=$(printf "$ARN" dynamodb table/flight-incidents)
TOPIC_ARN=$(printf "$ARN" sns drone-alerts)
OPS_ARN=$(printf "$ARN" sqs ops-inbox)
FEED_ARN=$(printf "$ARN" sqs position-feed)
RULE_ARN=$(printf "$ARN" events rule/geofence-events)

echo "== 1. IAM roles"
{ allow "logs:CreateLogGroup logs:CreateLogStream logs:PutLogEvents" "*"
  allow "dynamodb:PutItem" "$TABLE_ARN"
  allow "sns:Publish" "$TOPIC_ARN"; } | make_role geofence-alert-role lambda.amazonaws.com
# the IoT rules publish to SNS and send every position to SQS (see README: why not the "location" action)
{ allow "sns:Publish" "$TOPIC_ARN"
  allow "sqs:SendMessage" "$FEED_ARN"; } | make_role iot-rules-role iot.amazonaws.com

echo "== 2. DynamoDB table flight-incidents"
aws dynamodb create-table --table-name flight-incidents --billing-mode PAY_PER_REQUEST \
  --attribute-definitions AttributeName=droneId,AttributeType=S AttributeName=eventId,AttributeType=S \
  --key-schema AttributeName=droneId,KeyType=HASH AttributeName=eventId,KeyType=RANGE \
  --query TableDescription.TableStatus --output text
aws dynamodb wait table-exists --table-name flight-incidents

echo "== 3. SNS topic drone-alerts -> SQS ops-inbox"
aws sns create-topic --name drone-alerts --query TopicArn --output text
OPS_URL=$(aws sqs create-queue --queue-name ops-inbox --query QueueUrl --output text)
aws sqs set-queue-attributes --queue-url "$OPS_URL" --attributes "$(jq -nc --arg q "$OPS_ARN" --arg t "$TOPIC_ARN" \
  '{Policy:({Version:"2012-10-17",Statement:[{Effect:"Allow",Principal:{Service:"sns.amazonaws.com"},Action:"sqs:SendMessage",
    Resource:$q,Condition:{ArnEquals:{"aws:SourceArn":$t}}}]}|tojson)}')"
aws sns subscribe --topic-arn "$TOPIC_ARN" --protocol sqs --notification-endpoint "$OPS_ARN" \
  --attributes RawMessageDelivery=true --query SubscriptionArn --output text

echo "== 4. SQS queue position-feed (every telemetry point, read by relay.py)"
aws sqs create-queue --queue-name position-feed --query QueueUrl --output text

echo "== 5. Amazon Location: tracker drone-fleet, geofence collection no-fly-zones, geofence DEMO-ZONE"
# PositionFiltering is left at its default (TimeBased) on purpose, see README.
aws location create-tracker --tracker-name drone-fleet --query TrackerArn --output text
COLLECTION_ARN=$(aws location create-geofence-collection --collection-name no-fly-zones --query CollectionArn --output text)
echo "$COLLECTION_ARN"
ZONE=$("${PYTHON:-../.venv/bin/python}" -c "import flight, json; print(json.dumps({'Polygon': [flight.DEMO_ZONE]}))")
aws location put-geofence --collection-name no-fly-zones --geofence-id DEMO-ZONE --geometry "$ZONE" --query GeofenceId --output text
aws location associate-tracker-consumer --tracker-name drone-fleet --consumer-arn "$COLLECTION_ARN"

echo "== 6. Lambda geofence-alert (python3.12)"
(cd src && zip -q ../build/geofence-alert.zip geofence_alert.py)
aws lambda create-function --function-name geofence-alert --runtime python3.12 --handler geofence_alert.handler \
  --role "$(role_arn geofence-alert-role)" --zip-file fileb://build/geofence-alert.zip --timeout 15 \
  --environment "Variables={TABLE_NAME=flight-incidents,TOPIC_ARN=$TOPIC_ARN}" --query FunctionArn --output text
aws lambda wait function-active-v2 --function-name geofence-alert

echo "== 7. EventBridge rule geofence-events (default bus) -> Lambda geofence-alert"
aws events put-rule --name geofence-events \
  --event-pattern '{"source":["aws.geo"],"detail-type":["Location Geofence Event"]}' --query RuleArn --output text
aws lambda add-permission --function-name geofence-alert --statement-id events --action lambda:InvokeFunction \
  --principal events.amazonaws.com --source-arn "$RULE_ARN" --query Statement --output text >/dev/null
aws events put-targets --rule geofence-events --targets \
  "$(jq -nc --arg a "$(printf "$ARN" lambda function:geofence-alert)" '[{Id:"alert",Arn:$a}]')"

echo "== 8. IoT topic rules"
# Rule 1: altitude filter in SQL, straight to SNS. alertType tells the two kinds of alert apart in the queue.
aws iot create-topic-rule --rule-name altitude_alert --topic-rule-payload "$(jq -nc --arg t "$TOPIC_ARN" --arg r "$(role_arn iot-rules-role)" \
  '{sql:"SELECT *, topic(2) AS droneId, '"'ALTITUDE'"' AS alertType FROM '"'drones/+/telemetry'"' WHERE alt_m > 120",
    awsIotSqlVersion:"2016-03-23",
    actions:[{sns:{targetArn:$t,roleArn:$r,messageFormat:"RAW"}}]}')"
# Rule 2: every point goes to a queue. relay.py moves the points into the tracker (README: why).
aws iot create-topic-rule --rule-name track_position --topic-rule-payload "$(jq -nc --arg q "$(aws sqs get-queue-url --queue-name position-feed --query QueueUrl --output text)" --arg r "$(role_arn iot-rules-role)" \
  '{sql:"SELECT *, topic(2) AS droneId FROM '"'drones/+/telemetry'"'",awsIotSqlVersion:"2016-03-23",
    actions:[{sqs:{queueUrl:$q,roleArn:$r,useBase64:false}}]}')"

echo
echo "Done. Fly a drone: ../.venv/bin/python fly.py drone-01 && ../.venv/bin/python relay.py"
