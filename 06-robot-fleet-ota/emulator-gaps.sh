#!/usr/bin/env bash
# Three places where the emulator does something different from what the AWS docs describe. Prints what it
# sees; creates its own temporary resources (all named gap-*) and deletes them on exit.
# Usage: source ../emulator/env.sh PORT && ./deploy.sh && ./emulator-gaps.sh
set -uo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGION=${AWS_REGION:-us-east-1}
BUCKET="robot-policies-$ACCOUNT"
quiet() { "$@" >/dev/null 2>&1; }

cleanup() {
  for j in gap-placeholder gap-rate gap-abort; do quiet aws iot delete-job --job-id "$j" --force; done
  for r in gap_delta gap_accepted gap_custom; do quiet aws iot delete-topic-rule --rule-name "$r"; done
  quiet aws sqs delete-queue --queue-url "$(aws sqs get-queue-url --queue-name gap-rules --query QueueUrl --output text 2>/dev/null)"
  quiet aws iot-data delete-thing-shadow --thing-name gap-test /dev/null
  quiet aws iot delete-thing --thing-name gap-test
  quiet aws iam delete-role-policy --role-name gap-role --policy-name inline
  quiet aws iam delete-role --role-name gap-role
}
trap cleanup EXIT
cleanup  # leftovers of an earlier run

aws iam create-role --role-name gap-role --assume-role-policy-document \
  '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"iot.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null
aws iam put-role-policy --role-name gap-role --policy-name inline --policy-document \
  "$(jq -nc --arg b "arn:aws:s3:::$BUCKET/*" '{Version:"2012-10-17",Statement:[{Effect:"Allow",Action:["s3:GetObject","sqs:SendMessage"],Resource:"*"}]}')"
ROLE_ARN="arn:aws:iam::$ACCOUNT:role/gap-role"
THING_ARN=$(aws iot create-thing --thing-name gap-test --query thingArn --output text)

echo "== 1. Job-document placeholder \${aws:iot:s3-presigned-url-v2:...} with a presignedUrlConfig"
echo "   docs: https://docs.aws.amazon.com/iot/latest/developerguide/create-manage-jobs.html"
PLACEHOLDER="\${aws:iot:s3-presigned-url-v2:https://s3.$REGION.amazonaws.com/$BUCKET/walk-v2.onnx}"
aws iot create-job --job-id gap-placeholder --targets "$THING_ARN" \
  --document "$(jq -nc --arg u "$PLACEHOLDER" '{policy:"walk-v2",url:$u}')" \
  --presigned-url-config "roleArn=$ROLE_ARN,expiresInSec=300" --query jobId --output text
echo "document the robot gets from start-next-pending-job-execution:"
DOC=$(aws iot-jobs-data start-next-pending-job-execution --thing-name gap-test --query execution.jobDocument --output text)
echo "$DOC"
case "$DOC" in *'${aws:iot:s3-presigned-url-v2'*) echo "RESULT: placeholder was NOT replaced";; *) echo "RESULT: placeholder replaced";; esac
echo "describe-job presignedUrlConfig (sent roleArn and expiresInSec):"
aws iot describe-job --job-id gap-placeholder | jq -c .job.presignedUrlConfig

echo
echo "== 2. Rollout rate: create-job with maximumPerMinute=1 for the 5 robots"
echo "   docs: https://docs.aws.amazon.com/iot/latest/apireference/API_JobExecutionsRolloutConfig.html"
GROUP_ARN=$(aws iot describe-thing-group --thing-group-name ducks --query thingGroupArn --output text)
aws iot create-job --job-id gap-rate --targets "$GROUP_ARN" --document '{"policy":"walk-v2"}' \
  --job-executions-rollout-config maximumPerMinute=1 --query jobId --output text
sleep 3
echo "queuedAt of the 5 executions, 3 s after create-job (count, timestamp):"
aws iot list-job-executions-for-job --job-id gap-rate --query 'executionSummaries[].jobExecutionSummary.queuedAt' --output text \
  | tr '\t' '\n' | sort | uniq -c
echo "describe-job jobExecutionsRolloutConfig (sent maximumPerMinute=1):"
aws iot describe-job --job-id gap-rate | jq -c .job.jobExecutionsRolloutConfig

echo
echo "== 3. Rules on shadow topics"
echo "   docs: https://docs.aws.amazon.com/iot/latest/developerguide/device-shadow-mqtt.html (update/delta), https://docs.aws.amazon.com/iot/latest/developerguide/iot-sql-from.html"
QUEUE=$(aws sqs create-queue --queue-name gap-rules --query QueueUrl --output text)
for spec in "gap_delta|delta|\$aws/things/+/shadow/update/delta" "gap_accepted|accepted|\$aws/things/+/shadow/update/accepted" "gap_custom|custom|robots/+/hello"; do
  IFS='|' read -r name via topic <<<"$spec"
  aws iot create-topic-rule --rule-name "$name" --topic-rule-payload "$(jq -nc --arg v "$via" --arg t "$topic" --arg q "$QUEUE" --arg r "$ROLE_ARN" \
    '{sql:("SELECT \u0027"+$v+"\u0027 AS via, * FROM \u0027"+$t+"\u0027"),awsIotSqlVersion:"2016-03-23",actions:[{sqs:{queueUrl:$q,roleArn:$r,useBase64:false}}]}')"
done
aws iot-data update-thing-shadow --thing-name gap-test --cli-binary-format raw-in-base64-out \
  --payload '{"state":{"reported":{"policy":"walk-v1"}}}' /dev/null
aws iot-data update-thing-shadow --thing-name gap-test --cli-binary-format raw-in-base64-out \
  --payload '{"state":{"desired":{"policy":"walk-v2"}}}' /dev/null
echo "the shadow itself has a delta:"
aws iot-data get-thing-shadow --thing-name gap-test /dev/stdout | jq -c .state
aws iot-data publish --topic robots/gap/hello --cli-binary-format raw-in-base64-out --payload '{"hello":1}'
echo "messages that reached the queue in 8 s, by rule (count, rule):"
for _ in 1 2 3 4 5 6 7 8; do
  aws sqs receive-message --queue-url "$QUEUE" --max-number-of-messages 10 --wait-time-seconds 1 --query 'Messages[].Body' --output text
done | tr '\t' '\n' | grep '^{' | jq -r .via | sort | uniq -c
echo "(a rule on a plain topic is the control: it must show up above)"
