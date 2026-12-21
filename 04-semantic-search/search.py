"""Semantic product search: embed the query here, send the vector to the search API.
Usage: source ../emulator/env.sh PORT && .venv/bin/python search.py "shoes for muddy forest paths" [--category shoes] [--max-price 100] [--top 3]
"""
import argparse
import functools
import os
import time

import boto3
import requests

import embed


@functools.cache
def api_url():
    apis = boto3.client("apigatewayv2").get_apis()["Items"]
    return next(a["ApiEndpoint"] for a in apis if a["Name"] == "search-api")


def search(model, text, top=3, category=None, max_price=None):
    """Returns (response, embed_ms, api_ms)."""
    t = time.perf_counter()
    vector = embed.embed_query(model, text)
    embed_ms = (time.perf_counter() - t) * 1000
    body = {"vector": vector, "topK": top, "category": category, "maxPrice": max_price}
    t = time.perf_counter()
    r = requests.post(f"{api_url()}/search", json={k: v for k, v in body.items() if v is not None},
                      verify=os.environ["AWS_CA_BUNDLE"])
    return r, embed_ms, (time.perf_counter() - t) * 1000


def main():
    p = argparse.ArgumentParser()
    p.add_argument("query")
    p.add_argument("--top", type=int, default=3)
    p.add_argument("--category")
    p.add_argument("--max-price", type=float)
    a = p.parse_args()
    r, embed_ms, api_ms = search(embed.load(), a.query, a.top, a.category, a.max_price)
    print(f"query: {a.query!r}  filter: category={a.category} max-price={a.max_price}")
    print(f"HTTP {r.status_code} | embed {embed_ms:.0f} ms | API Gateway -> Lambda -> QueryVectors {api_ms:.0f} ms")
    if r.status_code != 200:
        raise SystemExit(r.text)
    results = r.json()["results"]
    for i, x in enumerate(results, 1):
        print(f"{i}. {x['name']:<28} {x['category']:<8} {x['price']:>4}   distance {x['distance']:.3f}")
    if not results:
        print("no results")


if __name__ == "__main__":
    main()
