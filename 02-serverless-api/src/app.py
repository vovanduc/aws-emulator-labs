"""Orders API: one Lambda behind an API Gateway HTTP API (payload format 2.0)."""
import json
import os
import uuid
from datetime import datetime, timezone
from decimal import Decimal

import boto3

table = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])


def respond(status, body):
    # DynamoDB returns numbers as Decimal; json needs int or float.
    def num(o):
        return int(o) if o == o.to_integral_value() else float(o)

    return {
        "statusCode": status,
        "headers": {"content-type": "application/json"},
        "body": json.dumps(body, default=num),
    }


def bad(message):
    return respond(400, {"message": message})


def parse_order(raw):
    try:
        data = json.loads(raw or "", parse_float=Decimal)
    except ValueError:
        return None, "body must be valid JSON"
    if not isinstance(data, dict):
        return None, "body must be a JSON object"
    customer, items = data.get("customer"), data.get("items")
    if not isinstance(customer, str) or not customer:
        return None, "customer is required"
    if not isinstance(items, list) or not items:
        return None, "items must be a non-empty list"
    total = Decimal(0)
    for item in items:
        ok = (
            isinstance(item, dict)
            and isinstance(item.get("sku"), str)
            and isinstance(item.get("qty"), int)
            and not isinstance(item["qty"], bool)
            and item["qty"] > 0
            and isinstance(item.get("price"), (int, Decimal))
            and not isinstance(item["price"], bool)
            and item["price"] >= 0
        )
        if not ok:
            return None, "each item needs sku (string), qty (integer > 0), price (number >= 0)"
        total += item["qty"] * item["price"]
    return {"customer": customer, "items": items, "total": total}, None


def create_order(event):
    order, error = parse_order(event.get("body"))
    if error:
        return bad(error)
    order.update(
        orderId=str(uuid.uuid4()),
        status="PENDING",
        createdAt=datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z"),
    )
    table.put_item(Item=order)
    return respond(201, order)


def get_order(event):
    item = table.get_item(Key={"orderId": event["pathParameters"]["orderId"]}).get("Item")
    return respond(200, item) if item else respond(404, {"message": "order not found"})


def list_orders(event):
    # shortcut: one Scan page (up to 1 MB), follow LastEvaluatedKey or switch to Query once the table grows.
    return respond(200, table.scan()["Items"])


ROUTES = {
    "POST /orders": create_order,
    "GET /orders": list_orders,
    "GET /orders/{orderId}": get_order,
}


def handler(event, context):
    route = ROUTES.get(event["routeKey"])
    return route(event) if route else respond(404, {"message": "route not found"})
