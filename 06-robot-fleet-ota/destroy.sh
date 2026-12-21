#!/usr/bin/env bash
# Delete everything deploy.sh and the scripts created. Safe to run twice: missing resources are skipped.
# Usage: source ../emulator/env.sh PORT && ./destroy.sh
set -uo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
BUCKET="robot-policies-$ACCOUNT"
try() { "$@" >/dev/null 2>&1 && echo "deleted: $*" | cut -c1-110 || echo "skipped: $*" | cut -c1-110; }

for j in $(aws iot list-jobs --query 'jobs[].jobId' --output text 2>/dev/null); do
  case "$j" in rollout-*|restore-*) try aws iot delete-job --job-id "$j" --force ;; esac
done
for i in 1 2 3 4 5; do
  try aws iot-data delete-thing-shadow --thing-name "duck-0$i" /dev/null
  try aws iot remove-thing-from-thing-group --thing-group-name ducks --thing-name "duck-0$i"
  try aws iot delete-thing --thing-name "duck-0$i"
done
try aws iot delete-thing-group --thing-group-name ducks
for v in v1 v2 v3; do try aws s3 rm "s3://$BUCKET/walk-$v.onnx"; done
try aws s3api delete-bucket --bucket "$BUCKET"
