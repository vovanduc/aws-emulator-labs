#!/usr/bin/env bash
# Deploy the event-driven Orders app to the emulator (or to a real account).
# Usage: source ../emulator/env.sh PORT && ./deploy.sh
set -euo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"

ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGION=${AWS_REGION:-us-east-1}
ARN="arn:aws:%s:$REGION:$ACCOUNT:%s"          # printf template: service, resource
role_arn() { printf "arn:aws:iam::$ACCOUNT:role/%s" "$1"; }
fn_arn()   { printf "$ARN" lambda "function:$1"; }
rm -rf build && mkdir build

# make_role NAME TRUSTED_SERVICE  (reads the policy statements, one JSON object per line, from stdin)
make_role() {
  aws iam create-role --role-name "$1" --assume-role-policy-document \
    "$(jq -nc --arg s "$2" '{Version:"2012-10-17",Statement:[{Effect:"Allow",Principal:{Service:$s},Action:"sts:AssumeRole"}]}')" >/dev/null
  aws iam put-role-policy --role-name "$1" --policy-name inline \
    --policy-document "$(jq -sc '{Version:"2012-10-17",Statement:.}')"
}
# allow "ACTION ACTION" "ARN ARN"  ->  one policy statement
allow() { jq -nc --arg a "$1" --arg r "$2" '{Effect:"Allow",Action:($a|split(" ")),Resource:($r|split(" "))}'; }

TABLE_ARN=$(printf "$ARN" dynamodb table/orders)
BUS_ARN=$(printf "$ARN" events event-bus/orders)
TOPIC_ARN=$(printf "$ARN" sns order-events)
SM_ARN=$(printf "$ARN" states stateMachine:order-workflow)
INTAKE_ARN=$(printf "$ARN" sqs order-intake)
RULE_ARN=$(printf "$ARN" events rule/orders/order-placed)
RESERVE_ARN=$(fn_arn reserve-stock)
CHARGE_ARN=$(fn_arn charge-payment)

echo "== 1. IAM roles"
{ allow "logs:CreateLogGroup logs:CreateLogStream logs:PutLogEvents" "*"
  allow "dynamodb:PutItem dynamodb:GetItem dynamodb:Scan" "$TABLE_ARN"
  allow "events:PutEvents" "$BUS_ARN"; } | make_role orders-api-role lambda.amazonaws.com
allow "logs:CreateLogGroup logs:CreateLogStream logs:PutLogEvents" "*" | make_role workflow-lambda-role lambda.amazonaws.com
{ allow "lambda:InvokeFunction" "$RESERVE_ARN $CHARGE_ARN"
  allow "dynamodb:UpdateItem" "$TABLE_ARN"
  allow "sns:Publish" "$TOPIC_ARN"; } | make_role order-workflow-role states.amazonaws.com
# the EventBridge Pipe reads order-intake and starts the state machine
{ allow "sqs:ReceiveMessage sqs:DeleteMessage sqs:GetQueueAttributes" "$INTAKE_ARN"
  allow "states:StartExecution" "$SM_ARN"; } | make_role intake-pipe-role pipes.amazonaws.com

echo "== 2. DynamoDB table orders"
aws dynamodb create-table --table-name orders --billing-mode PAY_PER_REQUEST \
  --attribute-definitions AttributeName=orderId,AttributeType=S \
  --key-schema AttributeName=orderId,KeyType=HASH --query TableDescription.TableStatus --output text
aws dynamodb wait table-exists --table-name orders

echo "== 3. SNS topic order-events -> SQS order-email, order-analytics"
aws sns create-topic --name order-events --query TopicArn --output text
for q in order-email order-analytics; do
  URL=$(aws sqs create-queue --queue-name "$q" --query QueueUrl --output text)
  QARN=$(aws sqs get-queue-attributes --queue-url "$URL" --attribute-names QueueArn --query Attributes.QueueArn --output text)
  # Without this policy SNS is not allowed to write to the queue (see break-and-fix.sh).
  POLICY=$(jq -nc --arg q "$QARN" --arg t "$TOPIC_ARN" '{Version:"2012-10-17",Statement:[{Effect:"Allow",
    Principal:{Service:"sns.amazonaws.com"},Action:"sqs:SendMessage",Resource:$q,Condition:{ArnEquals:{"aws:SourceArn":$t}}}]}')
  aws sqs set-queue-attributes --queue-url "$URL" --attributes "$(jq -nc --arg p "$POLICY" '{Policy:$p}')"
  aws sns subscribe --topic-arn "$TOPIC_ARN" --protocol sqs --notification-endpoint "$QARN" \
    --attributes RawMessageDelivery=true --query SubscriptionArn --output text
done

echo "== 4. Lambda functions (python3.12)"
make_fn() { # NAME FILE ROLE [ENV]
  (cd src && zip -q "../build/$1.zip" "$2.py")
  aws lambda create-function --function-name "$1" --runtime python3.12 --handler "$2.handler" \
    --role "$(role_arn "$3")" --zip-file "fileb://build/$1.zip" --timeout 15 \
    ${4:+--environment "$4"} --query FunctionArn --output text
}
make_fn orders-api orders_api orders-api-role "Variables={TABLE_NAME=orders,BUS_NAME=orders}"
make_fn reserve-stock reserve_stock workflow-lambda-role
make_fn charge-payment charge_payment workflow-lambda-role
for f in orders-api reserve-stock charge-payment; do aws lambda wait function-active-v2 --function-name "$f"; done

echo "== 5. Step Functions state machine order-workflow"
sed "s/__REGION__/$REGION/g; s/__ACCOUNT__/$ACCOUNT/g" statemachine.asl.json > build/statemachine.json
aws stepfunctions create-state-machine --name order-workflow --type STANDARD \
  --role-arn "$(role_arn order-workflow-role)" --definition file://build/statemachine.json \
  --query stateMachineArn --output text

echo "== 6. EventBridge bus orders + rule -> SQS order-intake"
aws events create-event-bus --name orders --query EventBusArn --output text
INTAKE_URL=$(aws sqs create-queue --queue-name order-intake --query QueueUrl --output text)
# Without this policy EventBridge may not write to the queue (see break-and-fix.sh, case 3).
aws sqs set-queue-attributes --queue-url "$INTAKE_URL" --attributes "$(jq -nc --arg q "$INTAKE_ARN" --arg r "$RULE_ARN" \
  '{Policy:({Version:"2012-10-17",Statement:[{Effect:"Allow",Principal:{Service:"events.amazonaws.com"},Action:"sqs:SendMessage",
    Resource:$q,Condition:{ArnEquals:{"aws:SourceArn":$r}}}]}|tojson)}')"
aws events put-rule --name order-placed --event-bus-name orders \
  --event-pattern '{"source":["orders.api"],"detail-type":["OrderPlaced"]}' --query RuleArn --output text
aws events put-targets --rule order-placed --event-bus-name orders --targets \
  "$(jq -nc --arg a "$INTAKE_ARN" '[{Id:"intake",Arn:$a,InputPath:"$.detail"}]')"

echo "== 7. EventBridge Pipe order-intake -> state machine (breaks the call chain, see README)"
# The SQS record carries the event as a JSON string in "body"; the template turns it into the state machine input.
PIPE_TARGET=$(jq -nc '{StepFunctionStateMachineParameters:{InvocationType:"FIRE_AND_FORGET"},
  InputTemplate:"{\"orderId\":\"<$.body.orderId>\",\"customer\":\"<$.body.customer>\",\"total\":<$.body.total>}"}')
aws pipes create-pipe --name intake-to-workflow --role-arn "$(role_arn intake-pipe-role)" \
  --source "$INTAKE_ARN" --source-parameters '{"SqsQueueParameters":{"BatchSize":1}}' \
  --target "$SM_ARN" --target-parameters "$PIPE_TARGET" \
  --desired-state RUNNING --query CurrentState --output text

echo "== 8. HTTP API orders-api"
API_ID=$(aws apigatewayv2 create-api --name orders-api --protocol-type HTTP --query ApiId --output text)
INT_ID=$(aws apigatewayv2 create-integration --api-id "$API_ID" --integration-type AWS_PROXY \
  --integration-uri "$(fn_arn orders-api)" --payload-format-version 2.0 --query IntegrationId --output text)
for route in "POST /orders" "GET /orders" "GET /orders/{orderId}"; do
  aws apigatewayv2 create-route --api-id "$API_ID" --route-key "$route" --target "integrations/$INT_ID" --query RouteKey --output text
done
aws apigatewayv2 create-stage --api-id "$API_ID" --stage-name '$default' --auto-deploy --query StageName --output text
aws lambda add-permission --function-name orders-api --statement-id apigw --action lambda:InvokeFunction \
  --principal apigateway.amazonaws.com --source-arn "arn:aws:execute-api:$REGION:$ACCOUNT:$API_ID/*/*" --query Statement --output text >/dev/null

echo
echo "Done. API endpoint: $(aws apigatewayv2 get-api --api-id "$API_ID" --query ApiEndpoint --output text)"
