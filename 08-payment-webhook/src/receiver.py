"""POST /payments/webhook: check the signature, check the body, queue it, answer 202."""
import base64
import hashlib
import hmac
import json
import os

import boto3

sqs = boto3.client("sqs")
SECRET = os.environ["WEBHOOK_SECRET"].encode()
QUEUE_URL = os.environ["QUEUE_URL"]


def reply(status, **body):
    return {"statusCode": status, "headers": {"content-type": "application/json"}, "body": json.dumps(body)}


def handler(event, context):
    raw = event.get("body") or ""
    raw = base64.b64decode(raw) if event.get("isBase64Encoded") else raw.encode()
    # The HMAC is over the bytes as received, never over re-serialized JSON.
    expected = "sha256=" + hmac.new(SECRET, raw, hashlib.sha256).hexdigest()
    given = (event.get("headers") or {}).get("x-signature", "")
    if not hmac.compare_digest(given.encode(), expected.encode()):
        return reply(401, message="bad signature")
    try:
        text = raw.decode()
        body = json.loads(text)
        payment_id, order_id, amount = body["paymentId"], body["orderId"], body["amount"]
    except (ValueError, KeyError, TypeError):
        return reply(400, message="body must be JSON with paymentId, orderId, amount")
    if not (isinstance(payment_id, str) and payment_id and isinstance(order_id, str) and order_id
            and type(amount) is int and amount > 0):
        return reply(400, message="paymentId and orderId are non-empty strings, amount is an integer above 0")
    # If this raises, the API answers 5xx and the gateway sends the webhook again. Never 202 before it succeeds.
    sqs.send_message(QueueUrl=QUEUE_URL, MessageBody=text)
    return reply(202, accepted=payment_id)
