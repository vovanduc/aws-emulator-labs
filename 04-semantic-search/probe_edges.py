"""Probe S3 Vectors edge cases on the emulator: limits, validation errors, filters, and the extra
GetVectors permission that AWS requires for filtered queries. Creates and deletes its own bucket.
Usage: source ../emulator/env.sh PORT && .venv/bin/python probe_edges.py
"""
import json
import time

import boto3
from botocore.exceptions import ClientError

B, I = "probe-edges", "idx"
c = boto3.client("s3vectors")
z = [0.1] * 4  # a tiny index is enough for these probes


def t(title, call):
    try:
        out = call()
        print(f"{title}: OK", json.dumps({k: v for k, v in out.items() if k != "ResponseMetadata"})[:200])
    except ClientError as e:
        code, msg = e.response["Error"]["Code"], e.response["Error"]["Message"]
        print(f"{title}: HTTP {e.response['ResponseMetadata']['HTTPStatusCode']} {code}: {msg[:230]}")


def q(**kw):
    return c.query_vectors(vectorBucketName=B, indexName=I, queryVector={"float32": z}, **kw)


c.create_vector_bucket(vectorBucketName=B)
c.create_index(vectorBucketName=B, indexName=I, dataType="float32", dimension=4, distanceMetric="cosine",
               metadataConfiguration={"nonFilterableMetadataKeys": ["note"]})
vecs = [{"key": f"k{i}", "data": {"float32": [1, i, 0, 1]}, "metadata": {"n": i, "note": "x", "tag": f"alpha-{i}"}} for i in range(60)]
t("put 60 vectors", lambda: c.put_vectors(vectorBucketName=B, indexName=I, vectors=vecs))
t("put 501 vectors", lambda: c.put_vectors(vectorBucketName=B, indexName=I, vectors=[
    {"key": f"b{i}", "data": {"float32": z}} for i in range(501)]))
t("put wrong dimension", lambda: c.put_vectors(vectorBucketName=B, indexName=I,
                                               vectors=[{"key": "bad", "data": {"float32": [1, 2, 3]}}]))
t("put same key twice (overwrite)", lambda: c.put_vectors(vectorBucketName=B, indexName=I,
                                                          vectors=[{"key": "k0", "data": {"float32": z}, "metadata": {"n": 99}}]))
print("k0 metadata after overwrite:", c.get_vectors(vectorBucketName=B, indexName=I, keys=["k0"], returnMetadata=True)["vectors"][0]["metadata"])
for k in (30, 100, 1000):
    t(f"query topK={k}", lambda k=k: {"returned": len(q(topK=k)["vectors"])})
t("query wrong dimension", lambda: c.query_vectors(vectorBucketName=B, indexName=I, queryVector={"float32": [1, 2, 3]}, topK=2))
t("filter on non-filterable key", lambda: q(topK=2, filter={"note": "x"}))
t("filter with unknown operator", lambda: q(topK=2, filter={"n": {"$bogus": 1}}))
t("filter $in", lambda: {"keys": [v["key"] for v in q(topK=5, filter={"n": {"$in": [3, 4]}})["vectors"]]})
t("filter $startsWith", lambda: {"keys": [v["key"] for v in q(topK=3, filter={"tag": {"$startsWith": "alpha-5"}})["vectors"]]})
t("get_vectors with a missing key", lambda: {"found": [v["key"] for v in c.get_vectors(
    vectorBucketName=B, indexName=I, keys=["k1", "nope"])["vectors"]]})
t("query missing index", lambda: c.query_vectors(vectorBucketName=B, indexName="nope", queryVector={"float32": z}, topK=2))
t("create bucket twice", lambda: c.create_vector_bucket(vectorBucketName=B))
t("create index with dimension 5000 (AWS max 4096)", lambda: c.create_index(
    vectorBucketName=B, indexName="big", dataType="float32", dimension=5000, distanceMetric="cosine"))
t("delete bucket that still has an index", lambda: c.delete_vector_bucket(vectorBucketName=B))
t0 = time.time()
c.delete_index(vectorBucketName=B, indexName=I)
c.delete_vector_bucket(vectorBucketName=B)
print(f"cleanup done in {time.time() - t0:.2f}s")
