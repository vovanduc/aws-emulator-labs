"""Same catalog, two embedding models: local BGE small (384) vs real Amazon Titan Text Embeddings v2 (1024).
Vectors for both live in S3 Vectors on the emulator; only the Titan calls go to real AWS.

Needs the lab deployed (./deploy.sh) and credentials for a real AWS account that may call
bedrock:InvokeModel in us-east-1, passed under SANDBOX_* names because env.sh drops AWS_* keys:
    source ../emulator/env.sh PORT
    SANDBOX_AWS_ACCESS_KEY_ID=... SANDBOX_AWS_SECRET_ACCESS_KEY=... SANDBOX_AWS_SESSION_TOKEN=... \
      .venv/bin/python bedrock_compare.py
"""
import json
import os
import time
from pathlib import Path

import boto3
import certifi

import embed

BUCKET, BGE_INDEX, TITAN_INDEX = "products-vectors", "products", "products-titan"
TITAN, TITAN_DIM = "amazon.titan-embed-text-v2:0", 1024

# Written before the first run. Expected ids: any of them in the top 3 counts as a hit.
QUERIES = [
    ("shoes for muddy forest paths", {"hiking-boots"}),
    ("something to keep my drink cold on a hot day", {"insulated-bottle"}),
    ("a quiet way to listen to music on a long flight", {"nc-headphones"}),
    ("gift for someone who wants better morning brews", {"pour-over-dripper", "burr-grinder", "gooseneck-kettle", "french-press"}),
    ("light to see the trail at night", {"headlamp"}),
    ("my back hurts after long hours at the computer", {"ergonomic-chair", "standing-desk"}),
    ("stay dry walking to work in a downpour", {"rain-boots"}),
    ("sleep warm under the stars in the mountains", {"sleeping-bag"}),
]

# Real AWS: explicit endpoint and the public CA bundle, so the emulator settings in the environment do not apply.
bedrock = boto3.Session(
    aws_access_key_id=os.environ["SANDBOX_AWS_ACCESS_KEY_ID"],
    aws_secret_access_key=os.environ["SANDBOX_AWS_SECRET_ACCESS_KEY"],
    aws_session_token=os.environ["SANDBOX_AWS_SESSION_TOKEN"],
    region_name="us-east-1",
).client("bedrock-runtime", endpoint_url="https://bedrock-runtime.us-east-1.amazonaws.com", verify=certifi.where())
s3v = boto3.client("s3vectors")  # the emulator, via env.sh
tokens = 0


def titan(text):
    global tokens
    out = json.loads(bedrock.invoke_model(modelId=TITAN, body=json.dumps(
        {"inputText": text, "dimensions": TITAN_DIM, "normalize": True}))["body"].read())
    tokens += out["inputTextTokenCount"]
    return out["embedding"]


def top3(index, vector):
    r = s3v.query_vectors(vectorBucketName=BUCKET, indexName=index, queryVector={"float32": vector},
                          topK=3, returnDistance=True)
    return [(v["key"], v["distance"]) for v in r["vectors"]]


def build_titan_index(items):
    if TITAN_INDEX not in [i["indexName"] for i in s3v.list_indexes(vectorBucketName=BUCKET)["indexes"]]:
        s3v.create_index(vectorBucketName=BUCKET, indexName=TITAN_INDEX, dataType="float32",
                         dimension=TITAN_DIM, distanceMetric="cosine")
    t = time.perf_counter()
    vectors = [titan(f"{i['name']}. {i['description']}") for i in items]
    ms = (time.perf_counter() - t) * 1000
    s3v.put_vectors(vectorBucketName=BUCKET, indexName=TITAN_INDEX, vectors=[
        {"key": i["id"], "data": {"float32": v}, "metadata": {"category": i["category"], "price": i["price"]}}
        for i, v in zip(items, vectors)])
    print(f"Titan v2 ({TITAN_DIM} dims): embedded {len(items)} items in {ms:.0f} ms "
          f"({ms / len(items):.0f} ms each, one InvokeModel per item), {tokens} input tokens")


def main():
    items = json.loads((Path(__file__).parent / "catalog.json").read_text())
    build_titan_index(items)
    bge = embed.load()
    hits = {"bge": 0, "titan": 0}
    firsts = {"bge": 0, "titan": 0}
    bge_ms, titan_ms = [], []
    for q, expected in QUERIES:
        t = time.perf_counter(); vb = embed.embed_query(bge, q); bge_ms.append((time.perf_counter() - t) * 1000)
        t = time.perf_counter(); vt = titan(q); titan_ms.append((time.perf_counter() - t) * 1000)
        rb, rt = top3(BGE_INDEX, vb), top3(TITAN_INDEX, vt)
        hb, ht = bool(expected & {k for k, _ in rb}), bool(expected & {k for k, _ in rt})
        hits["bge"] += hb; hits["titan"] += ht
        firsts["bge"] += rb[0][0] in expected; firsts["titan"] += rt[0][0] in expected
        print(f"\n{q!r}  expected one of {sorted(expected)}")
        print(f"  BGE   {'hit ' if hb else 'MISS'} " + ", ".join(f"{k} {d:.3f}" for k, d in rb))
        print(f"  Titan {'hit ' if ht else 'MISS'} " + ", ".join(f"{k} {d:.3f}" for k, d in rt))
    n = len(QUERIES)
    print(f"\nhits in top 3: BGE {hits['bge']}/{n}, Titan {hits['titan']}/{n}")
    print(f"expected item ranked first: BGE {firsts['bge']}/{n}, Titan {firsts['titan']}/{n}")
    print("distances are cosine on each model's own vectors; compare ranks, not numbers across models")
    print(f"query embedding, median: BGE {sorted(bge_ms)[n // 2]:.0f} ms (local CPU), "
          f"Titan {sorted(titan_ms)[n // 2]:.0f} ms (us-east-1 round trip from this machine)")
    print(f"Titan input tokens in total: {tokens}")


if __name__ == "__main__":
    main()
