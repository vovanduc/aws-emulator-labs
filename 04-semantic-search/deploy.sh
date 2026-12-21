#!/usr/bin/env bash
# Deploy the semantic product search to the emulator selected by `source ../emulator/env.sh PORT`,
# then embed the catalog on this machine and load it into S3 Vectors.
# Run it once on a fresh emulator (state is in memory); run ./destroy.sh before re-running.
# PYTHON=python ./deploy.sh uses another interpreter than .venv/bin/python (CI does).
set -euo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"

REGION="${AWS_REGION:-us-east-1}"
ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"
export VECTOR_BUCKET=products-vectors VECTOR_INDEX=products
INDEX_ARN="arn:aws:s3vectors:$REGION:$ACCOUNT:bucket/$VECTOR_BUCKET/index/$VECTOR_INDEX"
FN=search-api

echo "== 1. S3 Vectors: bucket $VECTOR_BUCKET, index $VECTOR_INDEX (384 dimensions, cosine)"
aws s3vectors create-vector-bucket --vector-bucket-name "$VECTOR_BUCKET" --query vectorBucketArn --output text
# description is stored with each vector but not filterable; category and price are
aws s3vectors create-index --vector-bucket-name "$VECTOR_BUCKET" --index-name "$VECTOR_INDEX" \
  --data-type float32 --dimension 384 --distance-metric cosine \
  --metadata-configuration '{"nonFilterableMetadataKeys":["description"]}' --query indexArn --output text

echo "== 2. IAM role: logs, and QueryVectors + GetVectors on this index (a filtered query needs both)"
aws iam create-role --role-name search-api-role \
  --assume-role-policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"lambda.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null
aws iam attach-role-policy --role-name search-api-role \
  --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
aws iam put-role-policy --role-name search-api-role --policy-name vectors \
  --policy-document "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":[\"s3vectors:QueryVectors\",\"s3vectors:GetVectors\"],\"Resource\":\"$INDEX_ARN\"}]}"

echo "== 3. Lambda $FN"
rm -rf build && mkdir build
(cd src && zip -q ../build/function.zip handler.py)
aws lambda create-function --function-name "$FN" --runtime python3.12 \
  --handler handler.handler --zip-file fileb://build/function.zip \
  --role "arn:aws:iam::$ACCOUNT:role/search-api-role" \
  --environment "Variables={VECTOR_BUCKET=$VECTOR_BUCKET,VECTOR_INDEX=$VECTOR_INDEX}" --query State --output text
aws lambda wait function-active-v2 --function-name "$FN"

echo "== 4. HTTP API: POST /search -> Lambda"
API_ID="$(aws apigatewayv2 create-api --name search-api --protocol-type HTTP --query ApiId --output text)"
INTEGRATION_ID="$(aws apigatewayv2 create-integration --api-id "$API_ID" --integration-type AWS_PROXY \
  --integration-uri "arn:aws:lambda:$REGION:$ACCOUNT:function:$FN" --payload-format-version 2.0 \
  --query IntegrationId --output text)"
aws apigatewayv2 create-route --api-id "$API_ID" --route-key 'POST /search' \
  --target "integrations/$INTEGRATION_ID" >/dev/null
aws apigatewayv2 create-stage --api-id "$API_ID" --stage-name '$default' --auto-deploy >/dev/null
aws lambda add-permission --function-name "$FN" --statement-id apigw-invoke \
  --action lambda:InvokeFunction --principal apigateway.amazonaws.com \
  --source-arn "arn:aws:execute-api:$REGION:$ACCOUNT:$API_ID/*/*" >/dev/null
aws apigatewayv2 get-api --api-id "$API_ID" --query ApiEndpoint --output text

echo "== 5. Embed the catalog on this machine and put the vectors"
"${PYTHON:-.venv/bin/python}" ingest.py
