#!/usr/bin/env bash
# Deploy runtime_probe.py as a throwaway function, print what the Lambda runs on, time cold vs warm invokes.
# Needs ./deploy.sh to have run first (it reuses the orders-api-role).
set -euo pipefail
cd "$(dirname "$0")"
PY=../../.venv/bin/python

zip -q /tmp/runtime-probe.zip runtime_probe.py
aws lambda create-function --function-name runtime-probe --runtime python3.12 \
  --handler runtime_probe.handler --zip-file fileb:///tmp/runtime-probe.zip \
  --role "arn:aws:iam::$(aws sts get-caller-identity --query Account --output text):role/orders-api-role" >/dev/null
aws lambda wait function-active-v2 --function-name runtime-probe

"$PY" - <<'PYEOF'
import json, time
import boto3

lam = boto3.client("lambda")

def invoke(label):
    t = time.perf_counter()
    r = lam.invoke(FunctionName="runtime-probe")
    body = r["Payload"].read()
    print(f"{label:<28} {(time.perf_counter() - t) * 1000:7.1f} ms  status={r['StatusCode']}")
    return json.loads(body)

first = invoke("invoke 1 (first)")
for n in range(2, 6):
    last = invoke(f"invoke {n} (warm?)")
print("module_age_s, 1st vs 5th invoke:", first["module_age_s"], last["module_age_s"])

lam.update_function_code(FunctionName="runtime-probe", ZipFile=open("/tmp/runtime-probe.zip", "rb").read())
lam.get_waiter("function_updated_v2").wait(FunctionName="runtime-probe")
after = invoke("invoke after code update")
print("module_age_s after update:", after["module_age_s"])
print("log stream 1st / after update:", first["env"]["AWS_LAMBDA_LOG_STREAM_NAME"], "/", after["env"]["AWS_LAMBDA_LOG_STREAM_NAME"])
print("\n--- full probe output (invoke 1) ---")
print(json.dumps(first, indent=2))
PYEOF

aws lambda delete-function --function-name runtime-probe >/dev/null
