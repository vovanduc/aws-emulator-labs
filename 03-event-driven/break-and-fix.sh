#!/usr/bin/env bash
# Three permission mistakes that fail quietly, each reproduced and then fixed.
# Uses its own bf-* resources, so it does not touch the deployed app. Needs a running emulator.
# Usage: source ../emulator/env.sh PORT && ./break-and-fix.sh
set -euo pipefail
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGION=${AWS_REGION:-us-east-1}
PORT=${AWS_ENDPOINT_URL##*:}

trust() { jq -nc --arg s "$1" '{Version:"2012-10-17",Statement:[{Effect:"Allow",Principal:{Service:$s},Action:"sts:AssumeRole"}]}'; }
# Policy that lets a service principal send to a queue, only for one source ARN.
queue_policy() { jq -nc --arg q "$1" --arg s "$2" --arg src "$3" \
  '{Policy:({Version:"2012-10-17",Statement:[{Effect:"Allow",Principal:{Service:$s},Action:"sqs:SendMessage",Resource:$q,Condition:{ArnEquals:{"aws:SourceArn":$src}}}]}|tojson)}'; }
# The emulator logs why it withheld a delivery. Only works when it runs in Docker (start.sh).
emu_log() { docker logs "aws-emulator-$PORT" 2>&1 | grep -F "$1" | tail -1 | cut -c1-600 || true; }
received() { aws sqs receive-message --queue-url "$1" --wait-time-seconds 3 --max-number-of-messages 10 \
  --query 'Messages[].Body' --output json | jq -c 'if . == null then "nothing arrived" else . end'; }
cleanup() {
  set +e
  aws sns delete-topic --topic-arn "arn:aws:sns:$REGION:$ACCOUNT:bf-topic" 2>/dev/null
  aws events remove-targets --rule bf-rule --event-bus-name bf-bus --ids t >/dev/null 2>&1
  aws events delete-rule --name bf-rule --event-bus-name bf-bus 2>/dev/null
  aws events delete-event-bus --name bf-bus 2>/dev/null
  aws stepfunctions delete-state-machine --state-machine-arn "arn:aws:states:$REGION:$ACCOUNT:stateMachine:bf-sm" 2>/dev/null
  for q in bf-queue bf-target; do aws sqs delete-queue --queue-url "$(aws sqs get-queue-url --queue-name $q --query QueueUrl --output text 2>/dev/null)" 2>/dev/null; done
  aws iam delete-role-policy --role-name bf-sfn-role --policy-name inline 2>/dev/null
  aws iam delete-role --role-name bf-sfn-role 2>/dev/null
}
trap cleanup EXIT
cleanup 2>/dev/null   # start clean if an earlier run was interrupted

echo "################ CASE 1: SNS topic -> SQS queue, queue has no policy for SNS"
TOPIC=$(aws sns create-topic --name bf-topic --query TopicArn --output text)
QURL=$(aws sqs create-queue --queue-name bf-queue --query QueueUrl --output text)
QARN=$(aws sqs get-queue-attributes --queue-url "$QURL" --attribute-names QueueArn --query Attributes.QueueArn --output text)
echo "-- subscribe works, publish works: neither call reports a problem"
aws sns subscribe --topic-arn "$TOPIC" --protocol sqs --notification-endpoint "$QARN" --attributes RawMessageDelivery=true --query SubscriptionArn --output text
aws sns publish --topic-arn "$TOPIC" --message "before-fix" --query MessageId --output text
sleep 3
echo "-- BROKEN: the delivery is asynchronous, so the failure shows up only as a missing message:"
received "$QURL"
echo "-- emulator log says:"; emu_log "queue's policy does not allow"
echo "-- FIX: queue policy that allows sns.amazonaws.com for this topic"
aws sqs set-queue-attributes --queue-url "$QURL" --attributes "$(queue_policy "$QARN" sns.amazonaws.com "$TOPIC")"
aws sns publish --topic-arn "$TOPIC" --message "after-fix" --query MessageId --output text
echo "-- FIXED (the message published before the fix is lost, SNS does not retry it):"
received "$QURL"

echo
echo "################ CASE 2: state machine role does not trust states.amazonaws.com"
aws iam create-role --role-name bf-sfn-role --assume-role-policy-document "$(trust lambda.amazonaws.com)" --query Role.Arn --output text
aws iam put-role-policy --role-name bf-sfn-role --policy-name inline --policy-document \
  '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":"dynamodb:ListTables","Resource":"*"}]}'
SM_DEF='{"StartAt":"List","States":{"List":{"Type":"Task","Resource":"arn:aws:states:::aws-sdk:dynamodb:listTables","End":true}}}'
echo "-- BROKEN: creating the state machine is accepted..."
SM=$(aws stepfunctions create-state-machine --name bf-sm --role-arn "arn:aws:iam::$ACCOUNT:role/bf-sfn-role" --definition "$SM_DEF" --query stateMachineArn --output text)
echo "$SM"
echo "-- ...the execution fails when its first task needs the role:"
EX=$(aws stepfunctions start-execution --state-machine-arn "$SM" --query executionArn --output text); sleep 3
aws stepfunctions describe-execution --execution-arn "$EX" --query '{status:status,error:error,cause:cause}' --output json | jq -c .
echo "-- FIX: put states.amazonaws.com in the role's trust policy"
aws iam update-assume-role-policy --role-name bf-sfn-role --policy-document "$(trust states.amazonaws.com)"
EX=$(aws stepfunctions start-execution --state-machine-arn "$SM" --query executionArn --output text); sleep 3
echo "-- FIXED:"
aws stepfunctions describe-execution --execution-arn "$EX" --query '{status:status,error:error}' --output json | jq -c .

echo
echo "################ CASE 3: EventBridge rule -> SQS queue, queue has no policy for events.amazonaws.com"
aws events create-event-bus --name bf-bus --query EventBusArn --output text
RULE=$(aws events put-rule --name bf-rule --event-bus-name bf-bus --event-pattern '{"source":["bf.app"]}' --query RuleArn --output text)
TURL=$(aws sqs create-queue --queue-name bf-target --query QueueUrl --output text)
TARN=$(aws sqs get-queue-attributes --queue-url "$TURL" --attribute-names QueueArn --query Attributes.QueueArn --output text)
aws events put-targets --rule bf-rule --event-bus-name bf-bus \
  --targets "$(jq -nc --arg a "$TARN" '[{Id:"t",Arn:$a}]')" --query FailedEntryCount --output text
put_event() { aws events put-events --entries "$(jq -nc --arg n "$1" '[{EventBusName:"bf-bus",Source:"bf.app",DetailType:"test",Detail:({n:$n}|tojson)}]')" \
  --query FailedEntryCount --output text; }
echo "-- BROKEN: PutEvents reports FailedEntryCount (0 = accepted by the bus; target delivery comes later):"
put_event before-fix; sleep 3
received "$TURL"
echo "-- the only trace is the rule's FailedInvocations metric (and the emulator log):"
aws cloudwatch get-metric-statistics --namespace AWS/Events --metric-name FailedInvocations \
  --dimensions Name=RuleName,Value=bf-rule --period 300 --statistics Sum \
  --start-time "$(python3 -c 'import datetime as d;print((d.datetime.now(d.timezone.utc)-d.timedelta(minutes=10)).strftime("%Y-%m-%dT%H:%M:%SZ"))')" \
  --end-time "$(python3 -c 'import datetime as d;print((d.datetime.now(d.timezone.utc)+d.timedelta(minutes=5)).strftime("%Y-%m-%dT%H:%M:%SZ"))')" \
  --query 'Datapoints[].{Sum:Sum,Timestamp:Timestamp}' --output json | jq -c .
emu_log "delivery was withheld"
echo "-- FIX: queue policy that allows events.amazonaws.com for this rule"
aws sqs set-queue-attributes --queue-url "$TURL" --attributes "$(queue_policy "$TARN" events.amazonaws.com "$RULE")"
put_event after-fix; sleep 3
echo "-- FIXED (the event sent before the fix is gone):"
received "$TURL"
echo
echo "break-and-fix: done, bf-* resources removed."
