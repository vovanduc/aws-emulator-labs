#!/usr/bin/env bash
# Reproduce the emulator behavior described in the README, one command at a time, and print what came back.
# Needs the pipeline deployed and at least one event already created (run camera_sim.py idle-hour first).
# Leaves two short-lived test objects in the evidence bucket (destroy.sh waits them out) and removes its other test data.
# Usage: source ../emulator/env.sh PORT && ./behavior-checks.sh
set -uo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGION=${AWS_REGION:-us-east-1}
BUCKET="evidence-$ACCOUNT"
SM_ARN="arn:aws:states:$REGION:$ACCOUNT:stateMachine:verify-event"
STREAM_ARN="arn:aws:kinesis:$REGION:$ACCOUNT:stream/detections"
step() { printf '\n== %s\n' "$1"; }
show() { echo "\$ $*"; "$@" 2>&1 | cut -c1-210; }       # print the command, then its output (errors included)
skipped() { aws logs filter-log-events --log-group-name /aws/lambda/dwell-engine --filter-pattern '"already exists, skipped"' \
              --output json | jq '.events | length'; }
mapping_state() { aws lambda list-event-source-mappings --function-name dwell-engine --query 'EventSourceMappings[0].State' --output text; }
wait_state() { local d=$((SECONDS + 60)); until [ "$(mapping_state)" = "$1" ]; do [ $SECONDS -lt $d ] || { echo "timed out: mapping not $1" >&2; exit 1; }; sleep 1; done; }

step "1. S3 Object Lock, COMPLIANCE, 30 s"
echo hello > /tmp/lock-check.txt
VID=$(aws s3api put-object --bucket "$BUCKET" --key checks/lock.txt --body /tmp/lock-check.txt --object-lock-mode COMPLIANCE \
  --object-lock-retain-until-date "$(date -u -v+30S +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '+30 seconds' +%Y-%m-%dT%H:%M:%SZ)" \
  --query VersionId --output text)
show aws s3api delete-object --bucket "$BUCKET" --key checks/lock.txt --version-id "$VID"
show aws s3api put-object-retention --bucket "$BUCKET" --key checks/lock.txt --version-id "$VID" \
  --retention "Mode=COMPLIANCE,RetainUntilDate=$(date -u -v+5S +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '+5 seconds' +%Y-%m-%dT%H:%M:%SZ)"
show aws s3api delete-object --bucket "$BUCKET" --key checks/lock.txt
show aws s3api get-object --bucket "$BUCKET" --key checks/lock.txt /tmp/lock-check.out
show aws s3api get-object --bucket "$BUCKET" --key checks/lock.txt --version-id "$VID" --query ContentLength /tmp/lock-check.out
show aws s3api list-object-versions --bucket "$BUCKET" --prefix checks/ --query '{versions: length(Versions), deleteMarkers: length(DeleteMarkers)}'
aws s3api create-bucket --bucket "plain-$ACCOUNT" >/dev/null
show aws s3api put-object --bucket "plain-$ACCOUNT" --key a --body /tmp/lock-check.txt --object-lock-mode COMPLIANCE --object-lock-retain-until-date 2031-01-01T00:00:00Z
aws s3api delete-bucket --bucket "plain-$ACCOUNT"
show aws s3api put-object --bucket "$BUCKET" --key checks/past.txt --body /tmp/lock-check.txt --object-lock-mode COMPLIANCE --object-lock-retain-until-date 2020-01-01T00:00:00Z
show aws s3api put-bucket-versioning --bucket "$BUCKET" --versioning-configuration Status=Suspended
rm -f /tmp/lock-check.txt /tmp/lock-check.out

step "2. StartExecution with a name that is already used"
N="check-$(date +%s)"; IN='{"event_id":"x","duration_seconds":1,"affected_workers":1}'
show aws stepfunctions start-execution --state-machine-arn "$SM_ARN" --name "$N" --input "$IN" --query executionArn --output text
show aws stepfunctions start-execution --state-machine-arn "$SM_ARN" --name "$N" --input "$IN" --query executionArn --output text
show aws stepfunctions start-execution --state-machine-arn "$SM_ARN" --name "$N" --input '{"event_id":"y"}' --query executionArn --output text
aws stepfunctions stop-execution --execution-arn "${SM_ARN/:stateMachine:/:execution:}:$N" >/dev/null
show aws stepfunctions start-execution --state-machine-arn "$SM_ARN" --name "$N" --input "$IN" --query executionArn --output text

step "3. Kinesis mapping: disable and enable, then delete and create again at TRIM_HORIZON"
BEFORE=$(skipped); echo "duplicate-skipped log lines so far: $BEFORE"
UUID=$(aws lambda list-event-source-mappings --function-name dwell-engine --query 'EventSourceMappings[0].UUID' --output text)
show aws lambda update-event-source-mapping --uuid "$UUID" --no-enabled --query State --output text; wait_state Disabled
show aws lambda update-event-source-mapping --uuid "$UUID" --enabled --query State --output text; wait_state Enabled
sleep 15  # a negative check: nothing is expected to arrive, so a fixed wait is the only way to look
echo "after disable/enable, 15 s later: $(skipped) (no replay if equal to $BEFORE)"
aws lambda delete-event-source-mapping --uuid "$UUID" --query State --output text
until [ "$(aws lambda list-event-source-mappings --function-name dwell-engine --query 'length(EventSourceMappings)' --output text)" = 0 ]; do sleep 1; done
START=$SECONDS
show aws lambda create-event-source-mapping --function-name dwell-engine --event-source-arn "$STREAM_ARN" \
  --starting-position TRIM_HORIZON --batch-size 100 --query State --output text
wait_state Enabled
until [ "$(skipped)" -gt "$BEFORE" ]; do [ $((SECONDS - START)) -lt 60 ] || { echo "no replay within 60 s" >&2; exit 1; }; sleep 1; done
echo "after delete + create: $(skipped) log lines; first replayed record handled $((SECONDS - START)) s after the create call"
