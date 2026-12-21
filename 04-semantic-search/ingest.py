"""Embed catalog.json on this machine and store the vectors in the S3 Vectors index.
Usage: source ../emulator/env.sh PORT && .venv/bin/python ingest.py   (deploy.sh runs it)
"""
import json
import os
import time
from pathlib import Path

import boto3

import embed

BUCKET = os.environ.get("VECTOR_BUCKET", "products-vectors")
INDEX = os.environ.get("VECTOR_INDEX", "products")


def main():
    items = json.loads((Path(__file__).parent / "catalog.json").read_text())
    t = time.perf_counter()
    model = embed.load()
    load_s = time.perf_counter() - t
    t = time.perf_counter()
    vectors = embed.embed_docs(model, [f"{i['name']}. {i['description']}" for i in items])
    embed_s = time.perf_counter() - t
    records = [
        {"key": i["id"], "data": {"float32": v},
         # category and price are filterable; description is declared non-filterable on the index
         "metadata": {"name": i["name"], "description": i["description"], "category": i["category"], "price": i["price"]}}
        for i, v in zip(items, vectors)
    ]
    t = time.perf_counter()
    s3v = boto3.client("s3vectors")
    for start in range(0, len(records), 500):  # PutVectors takes at most 500 vectors per call
        s3v.put_vectors(vectorBucketName=BUCKET, indexName=INDEX, vectors=records[start:start + 500])
    put_s = time.perf_counter() - t
    print(f"model {embed.MODEL} ({embed.REPO}@{embed.REVISION[:8]}), {embed.DIM} dimensions")
    print(f"model load {load_s:.2f} s | embedded {len(items)} items in {embed_s * 1000:.0f} ms "
          f"({embed_s * 1000 / len(items):.1f} ms each) | put-vectors {put_s * 1000:.0f} ms")


if __name__ == "__main__":
    main()
