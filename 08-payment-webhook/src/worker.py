"""SQS consumer: mark the order PAID and credit loyalty points.

MODE=naive  check "seen?", add to a balance, then mark it seen. An error fails the whole batch.
MODE=fixed  one conditional PutItem per payment (a ledger). An error fails only its own message.
"""
import json
import os
import time
from datetime import datetime, timezone

import boto3

ddb = boto3.client("dynamodb")
MODE = os.environ["MODE"]
# Test hooks, empty in normal runs.
RACE_BARRIER = int(os.environ.get("RACE_BARRIER") or 0)  # wait until this many runs passed the check
CRASH_AFTER_PAID = os.environ.get("CRASH_AFTER_PAID", "")  # this paymentId fails once between the two writes


def s(value):
    return {"S": value}


def peek_id(record):
    try:
        return json.loads(record["body"])["paymentId"]
    except (ValueError, KeyError, TypeError):
        return None


def barrier(payment_id, request_id):
    """Hold this run just before the credit until RACE_BARRIER runs of the same payment are here."""
    ddb.put_item(TableName="wh-runs", Item={"paymentId": s(payment_id), "runId": s(f"ARRIVED#{request_id}")})
    deadline = time.monotonic() + 2  # below the 3 s function timeout
    while ddb.query(TableName="wh-runs", ConsistentRead=True,
                    KeyConditionExpression="paymentId = :p AND begins_with(runId, :a)",
                    ExpressionAttributeValues={":p": s(payment_id), ":a": s("ARRIVED#")})["Count"] < RACE_BARRIER:
        if time.monotonic() > deadline:
            raise TimeoutError("barrier: the other run never arrived")
        time.sleep(0.05)


def mark_paid(order_id):
    """Fails with ConditionalCheckFailedException for an order that does not exist. Returns its customer."""
    return ddb.update_item(
        TableName="wh-orders", Key={"orderId": s(order_id)},
        UpdateExpression="SET #s = :paid", ConditionExpression="#s IN (:pending, :paid)",
        ExpressionAttributeNames={"#s": "status"},
        ExpressionAttributeValues={":paid": s("PAID"), ":pending": s("PENDING")},
        ReturnValues="ALL_NEW")["Attributes"]["customerId"]["S"]


def credit_naive(customer, payment_id, points, request_id):
    seen = {"customerId": s(customer), "entryId": s(f"SEEN#{payment_id}")}
    if "Item" in ddb.get_item(TableName="wh-points", Key=seen, ConsistentRead=True):
        print(f"duplicate payment skipped paymentId={payment_id}")
        return
    if RACE_BARRIER:
        barrier(payment_id, request_id)
    ddb.update_item(TableName="wh-points", Key={"customerId": s(customer), "entryId": s("BALANCE")},
                    UpdateExpression="ADD points :p", ExpressionAttributeValues={":p": {"N": str(points)}})
    ddb.put_item(TableName="wh-points", Item=seen)


def credit_fixed(customer, payment_id, order_id, points, request_id):
    if RACE_BARRIER:
        barrier(payment_id, request_id)
    try:
        ddb.put_item(TableName="wh-points", ConditionExpression="attribute_not_exists(entryId)",
                     Item={"customerId": s(customer), "entryId": s(f"PAY#{payment_id}"),
                           "points": {"N": str(points)}, "orderId": s(order_id)})
    except ddb.exceptions.ConditionalCheckFailedException:
        print(f"duplicate payment skipped paymentId={payment_id}")


def process(record, position, request_id):
    body = json.loads(record["body"])
    payment_id, order_id = body["paymentId"], body["orderId"]
    print(f"processing paymentId={payment_id}")
    # One row per run of a message: the tests count these rows, not log lines.
    ddb.put_item(TableName="wh-runs", Item={
        "paymentId": s(payment_id), "runId": s(f"{request_id}#{record['messageId']}"),
        "position": {"N": str(position)},
        "receiveCount": {"N": record.get("attributes", {}).get("ApproximateReceiveCount", "1")},
        "mode": s(MODE), "at": s(datetime.now(timezone.utc).isoformat())})
    customer = mark_paid(order_id)
    if payment_id == CRASH_AFTER_PAID:
        try:
            ddb.put_item(TableName="wh-runs", ConditionExpression="attribute_not_exists(runId)",
                         Item={"paymentId": s(payment_id), "runId": s("CRASHED")})
        except ddb.exceptions.ConditionalCheckFailedException:
            pass  # already crashed once
        else:
            raise RuntimeError(f"injected crash after PAID, before points, paymentId={payment_id}")
    points = body["amount"] // 10000
    if MODE == "naive":
        credit_naive(customer, payment_id, points, request_id)
    else:
        credit_fixed(customer, payment_id, order_id, points, request_id)


def handler(event, context):
    records = event["Records"]
    print("batch=" + json.dumps([peek_id(r) for r in records]))
    failed = []
    for position, record in enumerate(records):
        try:
            process(record, position, context.aws_request_id)
        except Exception as e:
            if MODE == "naive":
                raise  # the whole batch goes back to the queue
            print(f"failed paymentId={peek_id(record)} {type(e).__name__}")
            failed.append({"itemIdentifier": record["messageId"]})  # the SQS messageId, not the paymentId
    return {"batchItemFailures": failed}
