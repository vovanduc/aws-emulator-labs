"""Orders API (HTTP API payload 2.0): save the order, then announce it on EventBridge."""
import base64
import json
import os
import uuid
from datetime import datetime, timezone
from decimal import Decimal

import boto3

table = boto3.resource("dynamodb").Table(os.environ.get("TABLE_NAME", "orders"))
events = boto3.client("events")
BUS_NAME = os.environ.get("BUS_NAME", "orders")


def _number(o):
    """json.dumps hook. Money is Decimal everywhere; it becomes a JSON number only here, at the edge."""
    return int(o) if o == o.to_integral_value() else float(o)


def _json(status, body):
    return {
        "statusCode": status,
        "headers": {"content-type": "application/json"},
        "body": json.dumps(body, default=_number),
    }


def _parse_order(raw_body):
    """Return (order_fields, None) or (None, error message)."""
    try:
        body = json.loads(raw_body or "", parse_float=Decimal)  # prices never pass through float
    except ValueError:
        return None, "body must be valid JSON"
    if not isinstance(body, dict):
        return None, "body must be a JSON object"
    customer, items = body.get("customer"), body.get("items")
    if not isinstance(customer, str) or not customer:
        return None, "customer is required"
    if not isinstance(items, list) or not items:
        return None, "items must be a non-empty list"
    total = Decimal(0)
    clean = []
    for item in items:
        ok = (
            isinstance(item, dict)
            and isinstance(item.get("sku"), str)
            and isinstance(item.get("qty"), int) and item["qty"] > 0
            and isinstance(item.get("price"), (int, Decimal)) and not isinstance(item["price"], bool) and item["price"] >= 0
        )
        if not ok or isinstance(item["qty"], bool):
            return None, "each item needs sku (string), qty (integer > 0) and price (number >= 0)"
        price = Decimal(item["price"])
        clean.append({"sku": item["sku"], "qty": item["qty"], "price": price})
        total += price * item["qty"]
    # the client never sends the total: the server computes it
    return {"customer": customer, "items": clean, "total": total}, None


def create_order(event):
    raw_body = event.get("body")
    if event.get("isBase64Encoded") and raw_body:  # e.g. curl -d without a JSON content-type
        raw_body = base64.b64decode(raw_body).decode("utf-8", "replace")
    fields, error = _parse_order(raw_body)
    if error:
        return _json(400, {"message": error})
    order = {
        "orderId": str(uuid.uuid4()),
        **fields,
        "status": "PENDING",
        "createdAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    table.put_item(Item=order)
    # shortcut: no outbox. If PutEvents fails the order stays PENDING; add an outbox/retry when it matters.
    result = events.put_events(Entries=[{
        "EventBusName": BUS_NAME,
        "Source": "orders.api",
        "DetailType": "OrderPlaced",
        "Detail": json.dumps({"orderId": order["orderId"], "customer": order["customer"], "total": order["total"]},
                             default=_number),
    }])
    if result["FailedEntryCount"]:
        raise RuntimeError(f"PutEvents failed: {result['Entries']}")
    return _json(201, order)


def handler(event, context):
    route = event["routeKey"]
    if route == "POST /orders":
        return create_order(event)
    if route == "GET /orders":
        # shortcut: one Scan page (max 1 MB); add pagination if the table grows.
        return _json(200, table.scan()["Items"])
    if route == "GET /orders/{orderId}":
        item = table.get_item(Key={"orderId": event["pathParameters"]["orderId"]}).get("Item")
        return _json(200, item) if item else _json(404, {"message": "order not found"})
    return _json(404, {"message": f"no route {route}"})
