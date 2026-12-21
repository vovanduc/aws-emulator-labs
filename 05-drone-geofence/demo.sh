#!/usr/bin/env bash
# Fly one drone through DEMO-ZONE and print what every consumer received.
# Usage: source ../emulator/env.sh PORT && ./deploy.sh && ./demo.sh [DRONE_ID]
set -euo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
DRONE=${1:-drone-demo}
PY=../.venv/bin/python

echo "== flight: $($PY flight.py)"
echo "== publish every point to drones/$DRONE/telemetry (IoT Core)"
$PY fly.py "$DRONE"
echo "== relay the positions from SQS position-feed into the tracker"
$PY relay.py

echo "== wait for the ENTER and EXIT incidents in DynamoDB"
for i in $(seq 30); do
  N=$(aws dynamodb query --table-name flight-incidents --key-condition-expression 'droneId = :d' \
    --expression-attribute-values "{\":d\":{\"S\":\"$DRONE\"}}" --query Count --output text)
  [ "$N" -ge 2 ] && break; sleep 1
done
echo "-- flight-incidents for $DRONE (by SampleTime):"
aws dynamodb query --table-name flight-incidents --key-condition-expression 'droneId = :d' \
  --expression-attribute-values "{\":d\":{\"S\":\"$DRONE\"}}" --output json \
  | jq -r '.Items | map(map_values(.S)) | sort_by(.SampleTime)[] | "   \((.EventType + "     ")[0:5])  \(.GeofenceId)  \(.SampleTime)"'

echo "== ops-inbox: alerts by alertType"
URL=$(aws sqs get-queue-url --queue-name ops-inbox --query QueueUrl --output text)
BODIES=$(while :; do
  M=$(aws sqs receive-message --queue-url "$URL" --max-number-of-messages 10 --wait-time-seconds 3 --query 'Messages[].Body' --output json)
  [ "$M" = null ] && break; echo "$M" | jq -c '.[] | fromjson'
done)
echo "$BODIES" | jq -rs 'group_by(.alertType)[] | "   \(.[0].alertType): \(length)"'
echo "-- the geofence alerts:"
echo "$BODIES" | jq -r 'select(.alertType == "GEOFENCE") | "   \(.droneId) \(.eventType) \(.geofenceId) \(.sampleTime)"'
echo "-- first altitude alert:"
echo "$BODIES" | jq -r 'select(.alertType == "ALTITUDE") | "   \(.droneId) alt_m=\(.alt_m) at (\(.lat), \(.lon)) ts=\(.ts)"' | head -1
