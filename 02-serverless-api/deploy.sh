#!/usr/bin/env bash
# Deploy the Orders API to the emulator selected by `source emulator/env.sh PORT`.
# Run it once on a fresh emulator (state is in memory); run ./destroy.sh before re-running.
# SKIP_PERMISSION=1 skips `lambda add-permission` so you can see the 500 API Gateway returns without it.
set -euo pipefail
cd "$(dirname "$0")"

REGION="${AWS_REGION:-us-east-1}"
ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"
FN=orders-api

# 1. IAM role the Lambda runs as: trusts Lambda, writes logs, reads/writes the orders table.
aws iam create-role --role-name orders-api-role \
  --assume-role-policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"lambda.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null
aws iam attach-role-policy --role-name orders-api-role \
  --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
aws iam put-role-policy --role-name orders-api-role --policy-name orders-table \
  --policy-document "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":[\"dynamodb:PutItem\",\"dynamodb:GetItem\",\"dynamodb:Scan\"],\"Resource\":\"arn:aws:dynamodb:$REGION:$ACCOUNT:table/orders\"}]}"

# 2. DynamoDB table.
aws dynamodb create-table --table-name orders \
  --attribute-definitions AttributeName=orderId,AttributeType=S \
  --key-schema AttributeName=orderId,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST >/dev/null
aws dynamodb wait table-exists --table-name orders

# 3. Lambda function.
rm -f build/function.zip && mkdir -p build
(cd src && zip -q ../build/function.zip app.py)
aws lambda create-function --function-name "$FN" --runtime python3.12 \
  --handler app.handler --zip-file fileb://build/function.zip \
  --role "arn:aws:iam::$ACCOUNT:role/orders-api-role" \
  --environment 'Variables={TABLE_NAME=orders}' >/dev/null
aws lambda wait function-active-v2 --function-name "$FN"

# 4. HTTP API: Lambda proxy integration (payload 2.0), three routes, $default stage with auto-deploy.
API_ID="$(aws apigatewayv2 create-api --name orders-api --protocol-type HTTP --query ApiId --output text)"
INTEGRATION_ID="$(aws apigatewayv2 create-integration --api-id "$API_ID" --integration-type AWS_PROXY \
  --integration-uri "arn:aws:lambda:$REGION:$ACCOUNT:function:$FN" --payload-format-version 2.0 \
  --query IntegrationId --output text)"
for route in 'POST /orders' 'GET /orders' 'GET /orders/{orderId}'; do
  aws apigatewayv2 create-route --api-id "$API_ID" --route-key "$route" \
    --target "integrations/$INTEGRATION_ID" >/dev/null
done
aws apigatewayv2 create-stage --api-id "$API_ID" --stage-name '$default' --auto-deploy >/dev/null

# 5. Let API Gateway invoke the function (without this every request returns 500).
if [ -z "${SKIP_PERMISSION:-}" ]; then
  aws lambda add-permission --function-name "$FN" --statement-id apigw-invoke \
    --action lambda:InvokeFunction --principal apigateway.amazonaws.com \
    --source-arn "arn:aws:execute-api:$REGION:$ACCOUNT:$API_ID/*/*" >/dev/null
fi

aws apigatewayv2 get-api --api-id "$API_ID" --query ApiEndpoint --output text | tee .api-url
