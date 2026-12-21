#!/usr/bin/env bash
# Walk one order through the whole flow and print what happened at every step.
# Usage: source ../emulator/env.sh PORT && ./deploy.sh && ./demo.sh
set -euo pipefail
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGION=${AWS_REGION:-us-east-1}
SM_ARN="arn:aws:states:$REGION:$ACCOUNT:stateMachine:order-workflow"
API=$(aws apigatewayv2 get-apis --query "Items[?Name=='orders-api'].ApiEndpoint | [0]" --output text)
curl_api() { curl -s --cacert "$AWS_CA_BUNDLE" "$@"; }

wait_final() { # ORDER_ID -> prints status each second until it leaves PENDING
  for i in $(seq 30); do
    s=$(curl_api "$API/orders/$1" | jq -r .status); echo "  poll $i: $s"
    [ "$s" != PENDING ] && return; sleep 1
  done; echo "  still PENDING after 30 s" >&2; return 1
}
execution_of() { # ORDER_ID -> execution ARN whose input mentions the order
  for ex in $(aws stepfunctions list-executions --state-machine-arn "$SM_ARN" --query 'executions[].executionArn' --output text); do
    aws stepfunctions describe-execution --execution-arn "$ex" --query input --output text | grep -q "$1" && { echo "$ex"; return; }
  done
}
show_queues() { # ORDER_ID -> the messages about this order in each queue (other orders' messages are skipped)
  for q in order-email order-analytics; do
    echo "  $q:"
    aws sqs receive-message --queue-url "$(aws sqs get-queue-url --queue-name $q --query QueueUrl --output text)" \
      --max-number-of-messages 10 --wait-time-seconds 3 --query 'Messages[].Body' --output json \
      | jq -r --arg id "$1" '[.[]? | select(contains($id))] | if length == 0 then "    (no message)" else .[] | "    " + . end'
  done
}

place() { # NAME BODY
  echo; echo "################ $1"
  echo "\$ POST $API/orders   $2"
  R=$(curl_api -X POST "$API/orders" -H 'content-type: application/json' -d "$2"); echo "$R" | jq -c .
  ID=$(echo "$R" | jq -r .orderId)
  echo "-- poll GET /orders/$ID"; wait_final "$ID"
  echo "-- final item:"; curl_api "$API/orders/$ID" | jq -c '{orderId,status,total}'
  EX=$(execution_of "$ID"); echo "-- state machine execution:"
  aws stepfunctions describe-execution --execution-arn "$EX" --query '{status:status,input:input}' --output json | jq -c .
  echo "-- states it went through:"
  aws stepfunctions get-execution-history --execution-arn "$EX" --query "events[?type=='TaskStateEntered' || type=='ChoiceStateEntered' || type=='PassStateEntered' || type=='SucceedStateEntered'].stateEnteredEventDetails.name" --output text | tr '\t' '\n' | sed 's/^/    /'
  echo "-- messages about this order in the two queues:"; show_queues "$ID"
}

place "order of 39.98 (below the 1000 limit)" '{"customer":"an","items":[{"sku":"A1","qty":2,"price":19.99}]}'
LAST_OK=$ID
place "order of 1501 (above the limit)" '{"customer":"binh","items":[{"sku":"TV","qty":2,"price":750.5}]}'

echo; echo "################ duplicate delivery: start the workflow a second time for the confirmed order"
DUP=$(aws stepfunctions start-execution --state-machine-arn "$SM_ARN" \
  --input "$(jq -nc --arg id "$LAST_OK" '[{orderId:$id,customer:"an",total:39.98}]')" --query executionArn --output text)
sleep 4
aws stepfunctions describe-execution --execution-arn "$DUP" --query '{status:status}' --output json | jq -c .
echo "-- the conditional update refused, the Catch sent it to AlreadyProcessed, and the order is unchanged:"
aws stepfunctions get-execution-history --execution-arn "$DUP" --query "events[?type=='TaskFailed'].taskFailedEventDetails.error" --output text | sed 's/^/    TaskFailed: /'
aws stepfunctions get-execution-history --execution-arn "$DUP" --query "events[?type=='SucceedStateEntered'].stateEnteredEventDetails.name" --output text | sed 's/^/    ended in: /'
curl_api "$API/orders/$LAST_OK" | jq -c '{status}'
