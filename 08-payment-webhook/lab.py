"""Shared by tests/ and scenarios.py: switch the worker between naive and fixed, run a scenario, read results."""
import json
import time
import uuid
from concurrent.futures import ThreadPoolExecutor

import boto3

import gateway

lam, sqs, ddb = boto3.client("lambda"), boto3.client("sqs"), boto3.client("dynamodb")


def new_run_id():
    return uuid.uuid4().hex[:8]


def wait(what, condition, timeout=30):
    deadline = time.monotonic() + timeout
    while not (value := condition()):
        if time.monotonic() > deadline:
            raise TimeoutError(f"{what}: not within {timeout} s")
        time.sleep(0.5)
    return value


def queue_url(name="wh-payments"):
    return sqs.get_queue_url(QueueName=name)["QueueUrl"]


def queue_depth():
    a = sqs.get_queue_attributes(QueueUrl=queue_url(), AttributeNames=[
        "ApproximateNumberOfMessages", "ApproximateNumberOfMessagesNotVisible"])["Attributes"]
    return int(a["ApproximateNumberOfMessages"]) + int(a["ApproximateNumberOfMessagesNotVisible"])


def wait_queue_empty(timeout=60):
    wait("wh-payments empty", lambda: queue_depth() == 0, timeout)


def mapping():
    found = lam.list_event_source_mappings(FunctionName="wh-worker")["EventSourceMappings"]
    return next(m for m in found if m["EventSourceArn"].endswith(":wh-payments"))


def set_mapping(enabled, **changes):
    lam.update_event_source_mapping(UUID=mapping()["UUID"], Enabled=enabled, **changes)
    state = "Enabled" if enabled else "Disabled"
    wait(f"mapping {state}", lambda: mapping()["State"] == state, 60)


def set_mode(mode, barrier="", crash=""):
    env = {"MODE": mode, "RACE_BARRIER": barrier, "CRASH_AFTER_PAID": crash}
    types = ["ReportBatchItemFailures"] if mode == "fixed" else []
    current = lam.get_function_configuration(FunctionName="wh-worker")["Environment"]["Variables"]
    m = mapping()
    if current == env and m.get("FunctionResponseTypes", []) == types and m["State"] == "Enabled":
        return
    wait_queue_empty()
    set_mapping(False)
    lam.update_function_configuration(FunctionName="wh-worker", Environment={"Variables": env})
    lam.get_waiter("function_updated_v2").wait(FunctionName="wh-worker", WaiterConfig={"Delay": 1})
    set_mapping(True, FunctionResponseTypes=types)


def points(customer, mode):
    """The balance a customer has: a counter in naive mode, the sum of the ledger in fixed mode."""
    if mode == "naive":
        item = ddb.get_item(TableName="wh-points", ConsistentRead=True,
                            Key={"customerId": {"S": customer}, "entryId": {"S": "BALANCE"}}).get("Item")
        return int(item["points"]["N"]) if item else 0
    pages = ddb.get_paginator("query").paginate(
        TableName="wh-points", ConsistentRead=True,
        KeyConditionExpression="customerId = :c AND begins_with(entryId, :p)",
        ExpressionAttributeValues={":c": {"S": customer}, ":p": {"S": "PAY#"}})
    return sum(int(i["points"]["N"]) for page in pages for i in page["Items"])


def entry(customer, payment_id, mode):
    """The SEEN# (naive) or PAY# (fixed) item of a payment, or None."""
    prefix = "SEEN#" if mode == "naive" else "PAY#"
    return ddb.get_item(TableName="wh-points", ConsistentRead=True,
                        Key={"customerId": {"S": customer}, "entryId": {"S": prefix + payment_id}}).get("Item")


def rows(payment_id):
    return ddb.query(TableName="wh-runs", ConsistentRead=True, KeyConditionExpression="paymentId = :p",
                     ExpressionAttributeValues={":p": {"S": payment_id}})["Items"]


def runs(payment_id):
    """One row per run of a message (ARRIVED#... and CRASHED are markers of the test hooks)."""
    return [r for r in rows(payment_id) if "receiveCount" in r]


def order_status(order_id):
    return ddb.get_item(TableName="wh-orders", ConsistentRead=True,
                        Key={"orderId": {"S": order_id}})["Item"]["status"]["S"]


def reset_order(order_id):
    ddb.update_item(TableName="wh-orders", Key={"orderId": {"S": order_id}}, UpdateExpression="SET #s = :s",
                    ExpressionAttributeNames={"#s": "status"}, ExpressionAttributeValues={":s": {"S": "PENDING"}})


def dlq_ids():
    """Take every message out of the DLQ and return their paymentIds."""
    url, ids = queue_url("wh-payments-dlq"), set()
    while got := sqs.receive_message(QueueUrl=url, MaxNumberOfMessages=10, WaitTimeSeconds=1).get("Messages"):
        for m in got:
            ids.add(json.loads(m["Body"])["paymentId"])
            sqs.delete_message(QueueUrl=url, ReceiptHandle=m["ReceiptHandle"])
    return ids


def deliver(payment_id, order_id, amount):
    r = gateway.send(payment_id, order_id, amount)
    assert r.status_code == 202, f"{r.status_code} {r.text}"


def record(payment_id, order_id, amount, message_id):
    return {"messageId": message_id, "body": json.dumps({"paymentId": payment_id, "orderId": order_id, "amount": amount})}


def invoke_worker(records):
    """Call wh-worker directly with an SQS-shaped event. Returns (FunctionError or None, payload)."""
    r = lam.invoke(FunctionName="wh-worker", Payload=json.dumps({"Records": records}))
    return r.get("FunctionError"), json.loads(r["Payload"].read())


def gateway_retry(mode, run_id):
    """The gateway sends one payment 3 times (120,000 VND = 12 points, customer c-1)."""
    set_mode(mode)
    payment_id = f"p-3-{run_id}"
    before = points("c-1", mode)
    for _ in range(3):
        deliver(payment_id, "o-3", 120000)
    wait("3 runs", lambda: len(runs(payment_id)) >= 3, 60)
    wait_queue_empty()
    return {"payment_id": payment_id, "sends": 3, "runs": len(runs(payment_id)), "points": points("c-1", mode) - before}


def batch(mode, run_id):
    """10 webhooks of 1 point each (customer c-2) waiting in the queue, the 4th points at a missing order."""
    set_mode(mode)
    ids = [f"b-{i}-{run_id}" for i in range(10)]
    before = points("c-2", mode)
    set_mapping(False)
    for i, payment_id in enumerate(ids):
        deliver(payment_id, "o-404" if i == 3 else ("o-4", "o-5")[i % 2], 10000)
    set_mapping(True)
    wait_queue_empty(150)  # 3 receives, 19 s apart, then the redrive
    dead = dlq_ids()
    table = []
    for payment_id in ids:
        seen = runs(payment_id)
        table.append({"payment_id": payment_id, "runs": len(seen),
                      "max_receive": max((int(r["receiveCount"]["N"]) for r in seen), default=0),
                      "dlq": payment_id in dead, "credited": entry("c-2", payment_id, mode) is not None})
    return {"ids": ids, "bad": ids[3], "dead": dead & set(ids), "points": points("c-2", mode) - before, "table": table}


def race(mode, run_id):
    """Two runs of one payment (10 points, c-1) at the same time; the barrier makes both pass the check first."""
    set_mode(mode, barrier="2")
    payment_id = f"r-{run_id}"
    before = points("c-1", mode)
    event = [record(payment_id, "o-1", 100000, f"race-{run_id}")]
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(invoke_worker, [event, event]))
    for error, payload in results:
        assert error is None and payload == {"batchItemFailures": []}, (error, payload)
    return {"payment_id": payment_id, "runs": len(runs(payment_id)), "points": points("c-1", mode) - before}


def print_batch(result):
    print(f"{'paymentId':<16}{'runs':>5}{'receiveCount':>14}{'credited':>10}{'in DLQ':>8}")
    for r in result["table"]:
        mark = "  <- order o-404" if r["payment_id"] == result["bad"] else ""
        print(f"{r['payment_id']:<16}{r['runs']:>5}{r['max_receive']:>14}"
              f"{'yes' if r['credited'] else 'no':>10}{'yes' if r['dlq'] else 'no':>8}{mark}")
