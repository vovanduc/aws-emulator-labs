"""Show what Bedrock Runtime returns on the emulator for an embeddings model and for Converse.
Usage: source ../emulator/env.sh PORT && .venv/bin/python bedrock_probe.py
"""
import json

import boto3
from botocore.exceptions import ClientError

br = boto3.client("bedrock-runtime")


def show(title, call):
    print(f"\n### {title}")
    try:
        out = call()
        print("HTTP", out["ResponseMetadata"]["HTTPStatusCode"])
        return out
    except ClientError as e:
        print("HTTP", e.response["ResponseMetadata"]["HTTPStatusCode"], "| ClientError:", e.response["Error"]["Code"], "-", e.response["Error"]["Message"])


def embed(model, text, **extra):
    body = json.dumps({"inputText": text, **extra})
    out = show(f"InvokeModel {model} {extra or ''}", lambda: br.invoke_model(modelId=model, body=body))
    if out:
        raw = out["body"].read()
        print("content-type:", out["contentType"], "| body bytes:", len(raw))
        try:
            data = json.loads(raw)
        except ValueError:
            print("body is not JSON:", raw[:200])
            return
        print("keys:", list(data))
        vec = data.get("embedding")
        if vec is not None:
            print("embedding length:", len(vec), "| first 5:", vec[:5], "| all zero:", not any(vec))
        else:
            print("body:", json.dumps(data)[:300])
    return out


embed("amazon.titan-embed-text-v2:0", "waterproof hiking boots", dimensions=256, normalize=True)
embed("amazon.titan-embed-text-v2:0", "waterproof hiking boots")
embed("amazon.titan-embed-text-v2:0", "something completely different: cold brew coffee")
embed("amazon.titan-embed-text-v2:0", "waterproof hiking boots", dimensions=123)  # AWS accepts only 256, 512, 1024
show("InvokeModel titan v2, body without inputText",
     lambda: br.invoke_model(modelId="amazon.titan-embed-text-v2:0", body=json.dumps({"text": "x"})))
embed("cohere.embed-english-v3", "waterproof hiking boots")
embed("no.such-model:0", "x")

for model in ("amazon.nova-micro-v1:0", "us.amazon.nova-micro-v1:0"):
    out = show(f"Converse {model}", lambda m=model: br.converse(
        modelId=m, messages=[{"role": "user", "content": [{"text": "Recommend a boot for muddy trails"}]}]))
    if out:
        print("text:", out["output"]["message"]["content"][0]["text"])
        print("usage:", out["usage"])
