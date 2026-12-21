#!/usr/bin/env bash
# Reproduce the emulator limit that shaped this lab: a chain of nested in-process calls is
# cut off at depth 3. Needs the app deployed (./deploy.sh). Adds a throwaway rule + state machine, removes them at the end.
# Usage: source ../emulator/env.sh PORT && ./chain-depth-limit.sh
set -euo pipefail
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGION=${AWS_REGION:-us-east-1}
SM_LAMBDA="arn:aws:states:$REGION:$ACCOUNT:stateMachine:depth-probe-lambda"
SM_DDB="arn:aws:states:$REGION:$ACCOUNT:stateMachine:depth-probe-dynamodb"
API=$(aws apigatewayv2 get-apis --query "Items[?Name=='orders-api'].ApiEndpoint | [0]" --output text)

cleanup() {
  set +e
  aws events remove-targets --rule depth-probe --event-bus-name orders --ids lambda dynamodb >/dev/null 2>&1
  aws events delete-rule --name depth-probe --event-bus-name orders 2>/dev/null
  aws stepfunctions delete-state-machine --state-machine-arn "$SM_LAMBDA" 2>/dev/null
  aws stepfunctions delete-state-machine --state-machine-arn "$SM_DDB" 2>/dev/null
  aws iam delete-role-policy --role-name depth-probe-events-role --policy-name inline 2>/dev/null
  aws iam delete-role --role-name depth-probe-events-role 2>/dev/null
}
trap cleanup EXIT
cleanup 2>/dev/null

echo "== setup: a rule sends the same OrderPlaced event straight to two one-step state machines (one Lambda task, one DynamoDB task)"
aws iam create-role --role-name depth-probe-events-role --assume-role-policy-document \
  '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"events.amazonaws.com"},"Action":"sts:AssumeRole"}]}' --query Role.Arn --output text
aws iam put-role-policy --role-name depth-probe-events-role --policy-name inline --policy-document \
  "$(jq -nc --arg a "$SM_LAMBDA" --arg b "$SM_DDB" '{Version:"2012-10-17",Statement:[{Effect:"Allow",Action:"states:StartExecution",Resource:[$a,$b]}]}')"
LAMBDA_DEF=$(jq -nc --arg f "arn:aws:lambda:$REGION:$ACCOUNT:function:reserve-stock" \
  '{StartAt:"Reserve",States:{Reserve:{Type:"Task",Resource:"arn:aws:states:::lambda:invoke",Parameters:{FunctionName:$f,"Payload.$":"$"},End:true}}}')
DDB_DEF='{"StartAt":"Touch","States":{"Touch":{"Type":"Task","Resource":"arn:aws:states:::dynamodb:updateItem","Parameters":{"TableName":"orders","Key":{"orderId":{"S.$":"$.orderId"}},"UpdateExpression":"SET depthProbe = :v","ExpressionAttributeValues":{":v":{"S":"x"}}},"End":true}}}'
ROLE_ARN="arn:aws:iam::$ACCOUNT:role/order-workflow-role"
aws stepfunctions create-state-machine --name depth-probe-lambda --role-arn "$ROLE_ARN" --definition "$LAMBDA_DEF" --query stateMachineArn --output text
aws stepfunctions create-state-machine --name depth-probe-dynamodb --role-arn "$ROLE_ARN" --definition "$DDB_DEF" --query stateMachineArn --output text
aws events put-rule --name depth-probe --event-bus-name orders \
  --event-pattern '{"source":["orders.api"],"detail-type":["OrderPlaced"]}' --query RuleArn --output text
aws events put-targets --rule depth-probe --event-bus-name orders --targets "$(jq -nc --arg a "$SM_LAMBDA" --arg b "$SM_DDB" \
  --arg r "arn:aws:iam::$ACCOUNT:role/depth-probe-events-role" \
  '[{Id:"lambda",Arn:$a,RoleArn:$r,InputPath:"$.detail"},{Id:"dynamodb",Arn:$b,RoleArn:$r,InputPath:"$.detail"}]')"

last_executions() { for sm in "$SM_LAMBDA" "$SM_DDB"; do
  printf '  %-22s ' "${sm##*:}"
  aws stepfunctions describe-execution --execution-arn "$(aws stepfunctions list-executions \
    --state-machine-arn "$sm" --query 'executions[0].executionArn' --output text)" \
    --query '{status:status,error:error,cause:cause}' --output json | jq -c .
done; }
ORDER='{"customer":"depth","items":[{"sku":"A1","qty":1,"price":10}]}'

echo
echo "== chain A: HTTP API -> Lambda orders-api -> PutEvents -> rule -> state machine -> task   (the task would be the 4th nested call)"
curl -s --cacert "$AWS_CA_BUNDLE" -X POST "$API/orders" -H 'content-type: application/json' -d "$ORDER" | jq -c '{orderId,status}'
sleep 4; last_executions

echo
echo "== chain B: the same, but orders-api is invoked directly, no HTTP API in front   (the task is the 3rd nested call)"
aws lambda invoke --function-name orders-api --cli-binary-format raw-in-base64-out \
  --payload "$(jq -nc --arg b "$ORDER" '{routeKey:"POST /orders",body:$b}')" /dev/null --query StatusCode --output text
sleep 4; last_executions
