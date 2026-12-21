"""End-to-end test of the event-driven Orders app.

Needs a running emulator with the app deployed:
    source emulator/env.sh PORT && 03-event-driven/deploy.sh && .venv/bin/pytest 03-event-driven/tests -q
"""
import json
import os
import time

import boto3
import pytest
import requests

TIMEOUT = 30  # seconds to wait for the workflow to leave PENDING
CA = os.environ["AWS_CA_BUNDLE"]  # the emulator's certificate; env.sh sets it


@pytest.fixture(scope="module")
def api():
    apis = boto3.client("apigatewayv2").get_apis()["Items"]
    return next(a["ApiEndpoint"] for a in apis if a["Name"] == "orders-api")


def post_order(api, customer, items, **extra):
    r = requests.post(f"{api}/orders", json={"customer": customer, "items": items, **extra}, verify=CA)
    assert r.status_code == 201, r.text
    return r.json()


def wait_for_final_status(api, order_id):
    deadline, seen = time.time() + TIMEOUT, None
    while time.time() < deadline:
        seen = requests.get(f"{api}/orders/{order_id}", verify=CA).json()["status"]
        if seen != "PENDING":
            return seen
        time.sleep(1)
    pytest.fail(f"order {order_id} still {seen} after {TIMEOUT}s")


def drain(queue_name):
    """Read every message that arrives within a few seconds; return the bodies as dicts."""
    sqs = boto3.client("sqs")
    url = sqs.get_queue_url(QueueName=queue_name)["QueueUrl"]
    bodies = []
    while True:
        got = sqs.receive_message(QueueUrl=url, MaxNumberOfMessages=10, WaitTimeSeconds=3).get("Messages", [])
        if not got:
            return bodies
        bodies += [json.loads(m["Body"]) for m in got]


@pytest.fixture(scope="module")
def orders(api):
    """Place three orders once, wait for all of them, then reuse the result in every test."""
    placed = {
        "small": post_order(api, "an", [{"sku": "A1", "qty": 2, "price": 19.99}]),
        "big": post_order(api, "binh", [{"sku": "TV", "qty": 2, "price": 750.5}]),
        # the client claims total=1, the server must ignore it and compute 1500
        "forged": post_order(api, "cuong", [{"sku": "TV", "qty": 1, "price": 1500}], total=1),
    }
    for name, order in placed.items():
        order["final"] = wait_for_final_status(api, order["orderId"])
    return placed


def test_small_order_is_confirmed(orders):
    assert orders["small"]["status"] == "PENDING"  # what the API answered
    assert orders["small"]["total"] == 39.98
    assert orders["small"]["final"] == "CONFIRMED"


def test_order_above_1000_is_rejected(orders):
    assert orders["big"]["total"] == 1501
    assert orders["big"]["final"] == "REJECTED"


def test_total_is_computed_by_the_server(orders):
    assert orders["forged"]["total"] == 1500
    assert orders["forged"]["final"] == "REJECTED"


@pytest.mark.parametrize("queue", ["order-email", "order-analytics"])
def test_each_queue_gets_exactly_one_message_per_order(orders, queue):
    messages = drain(queue)
    for order in orders.values():
        mine = [m for m in messages if m["orderId"] == order["orderId"]]
        assert len(mine) == 1, f"{queue}: {len(mine)} messages for {order['orderId']}"
        assert mine[0]["status"] == order["final"]


def test_bad_body_gets_400(api):
    r = requests.post(f"{api}/orders", json={"customer": "an"}, verify=CA)
    assert r.status_code == 400 and "items" in r.json()["message"]
