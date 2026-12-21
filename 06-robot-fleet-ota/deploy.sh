#!/usr/bin/env bash
# Create the fleet: S3 bucket with three fake policy files, 5 things in the group "ducks", one shadow each.
# Usage: source ../emulator/env.sh PORT && ./deploy.sh
set -euo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"

ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
BUCKET="robot-policies-$ACCOUNT"
BATTERY=(92 88 75 64 51)

echo "== 1. S3 bucket $BUCKET with walk-v1, walk-v2 and walk-v3 (fake bytes, not real ONNX models)"
aws s3api create-bucket --bucket "$BUCKET" --query Location --output text
for v in v1 v2 v3; do
  printf 'FAKE-ONNX walk-%s\n' "$v" | aws s3 cp - "s3://$BUCKET/walk-$v.onnx" --only-show-errors
  echo "walk-$v.onnx  sha256 $(printf 'FAKE-ONNX walk-%s\n' "$v" | shasum -a 256 | cut -c1-16)..."
done

echo "== 2. Thing group ducks and 5 things"
aws iot create-thing-group --thing-group-name ducks --query thingGroupArn --output text
for i in 1 2 3 4 5; do
  aws iot create-thing --thing-name "duck-0$i" --query thingArn --output text
  aws iot add-thing-to-thing-group --thing-group-name ducks --thing-name "duck-0$i"
done

echo "== 3. Shadows: every robot reports walk-v1 and its battery, nobody has a desired state yet"
for i in 1 2 3 4 5; do
  aws iot-data update-thing-shadow --thing-name "duck-0$i" --cli-binary-format raw-in-base64-out \
    --payload "$(jq -nc --argjson b "${BATTERY[$((i-1))]}" '{state:{reported:{policy:"walk-v1",battery_pct:$b}}}')" /dev/null
  echo "duck-0$i reported walk-v1, battery ${BATTERY[$((i-1))]}%"
done

echo
echo "Done. Try: ../.venv/bin/python fleet_table.py"
