#!/usr/bin/env bash
# Delete everything deploy.sh created. Safe to run twice: missing resources are skipped.
# Usage: source ../emulator/env.sh PORT && ./destroy.sh
set -uo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
try() { "$@" >/dev/null 2>&1 && echo "deleted: $*" | cut -c1-110 || echo "skipped: $*" | cut -c1-110; }

API_ID=$(aws apigatewayv2 get-apis --query "Items[?Name=='search-api'].ApiId | [0]" --output text 2>/dev/null)
[ -n "$API_ID" ] && [ "$API_ID" != None ] && try aws apigatewayv2 delete-api --api-id "$API_ID"
try aws lambda delete-function --function-name search-api
try aws s3vectors delete-index --vector-bucket-name products-vectors --index-name products
try aws s3vectors delete-vector-bucket --vector-bucket-name products-vectors
try aws iam delete-role-policy --role-name search-api-role --policy-name vectors
try aws iam detach-role-policy --role-name search-api-role --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
try aws iam delete-role --role-name search-api-role
rm -rf build
