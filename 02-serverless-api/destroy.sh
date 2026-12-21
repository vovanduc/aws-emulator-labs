#!/usr/bin/env bash
# Delete everything deploy.sh created, in reverse order.
set -euo pipefail
cd "$(dirname "$0")"

for api_id in $(aws apigatewayv2 get-apis --query "Items[?Name=='orders-api'].ApiId" --output text); do
  aws apigatewayv2 delete-api --api-id "$api_id" >/dev/null
done
aws lambda delete-function --function-name orders-api >/dev/null
aws dynamodb delete-table --table-name orders >/dev/null
aws dynamodb wait table-not-exists --table-name orders
aws iam delete-role-policy --role-name orders-api-role --policy-name orders-table
aws iam detach-role-policy --role-name orders-api-role \
  --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
aws iam delete-role --role-name orders-api-role
rm -rf .api-url build
echo destroyed
