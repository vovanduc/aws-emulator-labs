"""Latency of the three steps of a search, median and p95 over N runs.
Usage: source ../emulator/env.sh PORT && .venv/bin/python bench.py [N]
"""
import statistics
import sys
import time

import boto3

import embed
import ingest
import search

N = int(sys.argv[1]) if len(sys.argv) > 1 else 50
QUERY = "shoes for muddy forest paths"
model, s3v = embed.load(), boto3.client("s3vectors")
vec = embed.embed_query(model, QUERY)


def measure(label, fn):
    times = []
    for _ in range(N):
        t = time.perf_counter()
        fn()
        times.append((time.perf_counter() - t) * 1000)
    times.sort()
    print(f"{label:<58} median {statistics.median(times):6.1f} ms   p95 {times[int(N * 0.95) - 1]:6.1f} ms")


def query(**kw):
    return lambda: s3v.query_vectors(vectorBucketName=ingest.BUCKET, indexName=ingest.INDEX,
                                     queryVector={"float32": vec}, topK=3, returnMetadata=True, **kw)


print(f"{N} runs each, {embed.DIM} dimensions")
measure("embed one query (local CPU)", lambda: embed.embed_query(model, QUERY))
measure("QueryVectors direct, no filter", query())
measure("QueryVectors direct, category + price filter",
        query(filter={"$and": [{"category": {"$eq": "shoes"}}, {"price": {"$lte": 100}}]}))
search.api_url()  # resolve the endpoint once, outside the timing
measure("embed + POST /search (HTTP API -> Lambda -> QueryVectors)", lambda: search.search(model, QUERY))
