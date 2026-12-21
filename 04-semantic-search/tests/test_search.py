"""End-to-end test of the semantic search. Needs the emulator running and the lab deployed:
    source emulator/env.sh PORT && cd 04-semantic-search && ./deploy.sh && .venv/bin/pytest -q
"""
import json

import boto3
import pytest

import embed
import search

# Written before the first run. Each expected item shares no word with its query.
QUERIES = [
    ("shoes for muddy forest paths", "hiking-boots"),
    ("something to keep my drink cold on a hot day", "insulated-bottle"),
    ("a quiet way to listen to music on a long flight", "nc-headphones"),
]


@pytest.fixture(scope="module")
def model():
    return embed.load()


def ask(model, text, **kw):
    r, _, _ = search.search(model, text, **kw)
    assert r.status_code == 200, r.text
    return r.json()["results"]


@pytest.mark.parametrize("query,expected", QUERIES)
def test_expected_item_is_in_the_top_3(model, query, expected):
    ids = [x["id"] for x in ask(model, query, top=3)]
    assert expected in ids, f"{query!r} -> {ids}"


def test_category_filter_excludes_other_categories(model):
    results = ask(model, "shoes for muddy forest paths", top=5, category="audio")
    assert results and {x["category"] for x in results} == {"audio"}


def test_price_filter_excludes_expensive_items(model):
    unfiltered = [x["id"] for x in ask(model, "shoes for muddy forest paths", top=3)]
    assert "hiking-boots" in unfiltered  # 140, over the limit below
    results = ask(model, "shoes for muddy forest paths", top=5, category="shoes", max_price=100)
    assert results and all(x["category"] == "shoes" and x["price"] <= 100 for x in results)
    assert "hiking-boots" not in [x["id"] for x in results]


def test_no_match_returns_an_empty_list(model):
    assert ask(model, "anything", category="garden") == []


def test_bad_vector_is_rejected():
    r = search.requests.post(f"{search.api_url()}/search", json={"vector": [1, 2, 3]},
                             verify=search.os.environ["AWS_CA_BUNDLE"])
    assert r.status_code == 400


def test_filtered_query_needs_get_vectors_permission(model):
    """AWS requires s3vectors:GetVectors next to QueryVectors for filters and metadata; so does the emulator."""
    iam = boto3.client("iam")
    arn = f"arn:aws:s3vectors:{boto3.session.Session().region_name}:{boto3.client('sts').get_caller_identity()['Account']}" \
          ":bucket/products-vectors/index/products"

    def policy(*actions):
        iam.put_role_policy(RoleName="search-api-role", PolicyName="vectors", PolicyDocument=json.dumps(
            {"Version": "2012-10-17", "Statement": [{"Effect": "Allow", "Action": list(actions), "Resource": arn}]}))

    try:
        policy("s3vectors:QueryVectors")
        r, _, _ = search.search(model, "shoes for muddy forest paths", category="shoes")
        assert r.status_code == 500
    finally:
        policy("s3vectors:QueryVectors", "s3vectors:GetVectors")
    assert ask(model, "shoes for muddy forest paths", category="shoes")
