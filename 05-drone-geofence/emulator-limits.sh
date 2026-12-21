#!/usr/bin/env bash
# Reproduce the two emulator limits that decide how positions reach the tracker in this lab.
# Needs the lab deployed (./deploy.sh). Adds throwaway resources and removes them at the end.
# Usage: source ../emulator/env.sh PORT && ./emulator-limits.sh
set -euo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGION=${AWS_REGION:-us-east-1}
ROLE_ARN="arn:aws:iam::$ACCOUNT:role/iot-rules-role"
cleanup() {
  set +e
  aws iot delete-topic-rule --rule-name probe_location >/dev/null 2>&1
  aws lambda delete-function --function-name probe-location-client >/dev/null 2>&1
  aws sqs delete-queue --queue-url "$(aws sqs get-queue-url --queue-name probe-feed --query QueueUrl --output text 2>/dev/null)" >/dev/null 2>&1
  [ -n "${TMP:-}" ] && rm -rf "$TMP"
}
trap cleanup EXIT
cleanup 2>/dev/null
TMP=$(mktemp -d)

echo "== limit 1: the IoT rule action \"location\" is accepted and then does nothing"
echo "   one rule, three actions on the same topic: SQS (control), location with substitution templates, location with fixed values"
Q=$(aws sqs create-queue --queue-name probe-feed --query QueueUrl --output text)
aws iam put-role-policy --role-name iot-rules-role --policy-name probe --policy-document \
  "$(jq -nc --arg q "arn:aws:sqs:$REGION:$ACCOUNT:probe-feed" --arg t "arn:aws:geo:$REGION:$ACCOUNT:tracker/drone-fleet" \
  '{Version:"2012-10-17",Statement:[{Effect:"Allow",Action:"sqs:SendMessage",Resource:$q},{Effect:"Allow",Action:"geo:BatchUpdateDevicePosition",Resource:$t}]}')"
aws iot create-topic-rule --rule-name probe_location --topic-rule-payload "$(jq -nc --arg q "$Q" --arg r "$ROLE_ARN" \
  '{sql:"SELECT * FROM '"'probe/telemetry'"'",awsIotSqlVersion:"2016-03-23",actions:[
    {sqs:{queueUrl:$q,roleArn:$r,useBase64:false}},
    {location:{roleArn:$r,trackerName:"drone-fleet",deviceId:"${topic(2)}",latitude:"${lat}",longitude:"${lon}",
      timestamp:{value:"${ts}",unit:"SECONDS"}}},
    {location:{roleArn:$r,trackerName:"drone-fleet",deviceId:"fixed-device",latitude:"10.7769",longitude:"106.7009"}}]}')"
aws iot-data publish --topic probe/telemetry --cli-binary-format raw-in-base64-out \
  --payload "{\"ts\":$(date +%s),\"lat\":10.7769,\"lon\":106.7009}" >/dev/null
sleep 3
echo -n "   messages the SQS action delivered:      "
aws sqs receive-message --queue-url "$Q" --wait-time-seconds 3 --query 'length(Messages || `[]`)' --output text
for d in telemetry fixed-device; do
  echo -n "   positions stored for device \"$d\": "
  aws location get-device-position-history --tracker-name drone-fleet --device-id "$d" --query 'length(DevicePositions)' --output text
done

echo
echo "== limit 2: the boto3 inside the emulator's Lambda has no Amazon Location client (creating it works, the first call fails)"
cat > "$TMP/probe.py" <<'PY'
import boto3
def handler(event, context):
    boto3.client("location").list_trackers()
PY
(cd "$TMP" && zip -q probe.zip probe.py)
aws lambda create-function --function-name probe-location-client --runtime python3.12 --handler probe.handler \
  --role "arn:aws:iam::$ACCOUNT:role/geofence-alert-role" --zip-file "fileb://$TMP/probe.zip" >/dev/null
aws lambda wait function-active-v2 --function-name probe-location-client
aws lambda invoke --function-name probe-location-client "$TMP/out.json" --query FunctionError --output text
jq -r '.errorType + ": " + (.errorMessage | .[0:190])' "$TMP/out.json"
aws iam delete-role-policy --role-name iot-rules-role --policy-name probe >/dev/null
