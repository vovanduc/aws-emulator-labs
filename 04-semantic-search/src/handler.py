"""Search API: one Lambda behind an HTTP API. The client sends the query vector; the Lambda asks S3 Vectors."""
import json
import os

import boto3

s3v = boto3.client("s3vectors")
BUCKET, INDEX = os.environ["VECTOR_BUCKET"], os.environ["VECTOR_INDEX"]
DIM = 384


def respond(status, body):
    return {"statusCode": status, "headers": {"content-type": "application/json"}, "body": json.dumps(body)}


def build_filter(category, max_price):
    conds = []
    if category is not None:
        conds.append({"category": {"$eq": category}})
    if max_price is not None:
        conds.append({"price": {"$lte": max_price}})
    return {"$and": conds} if len(conds) > 1 else conds[0] if conds else None


def handler(event, context):
    try:
        req = json.loads(event.get("body") or "")
    except ValueError:
        return respond(400, {"message": "body must be valid JSON"})
    vec = req.get("vector") if isinstance(req, dict) else None
    if not (isinstance(vec, list) and len(vec) == DIM and all(isinstance(x, (int, float)) for x in vec)):
        return respond(400, {"message": f"vector must be a list of {DIM} numbers"})
    top_k = req.get("topK", 3)
    if not isinstance(top_k, int) or isinstance(top_k, bool) or not 1 <= top_k <= 30:
        return respond(400, {"message": "topK must be an integer from 1 to 30"})
    category, max_price = req.get("category"), req.get("maxPrice")
    if category is not None and not isinstance(category, str):
        return respond(400, {"message": "category must be a string"})
    if max_price is not None and (not isinstance(max_price, (int, float)) or isinstance(max_price, bool)):
        return respond(400, {"message": "maxPrice must be a number"})
    args = dict(vectorBucketName=BUCKET, indexName=INDEX, queryVector={"float32": vec},
                topK=top_k, returnMetadata=True, returnDistance=True)
    flt = build_filter(category, max_price)
    if flt:
        args["filter"] = flt
    out = s3v.query_vectors(**args)
    return respond(200, {"results": [
        {"id": v["key"], "distance": v["distance"], **v["metadata"]} for v in out["vectors"]]})
