"""A pretend payment gateway: sign a webhook and send it.

CLI: python gateway.py PAYMENT_ID ORDER_ID AMOUNT [--repeat N]
Needs deploy.sh (it writes .api-url and .webhook-secret) and AWS_CA_BUNDLE for the emulator (env.sh sets it).
"""
import argparse
import hashlib
import hmac
import json
import os
from pathlib import Path

import requests

HERE = Path(__file__).parent


def sign(body: bytes, secret: str) -> str:
    return "sha256=" + hmac.new(secret.encode(), body, hashlib.sha256).hexdigest()


def secret() -> str:
    return (HERE / ".webhook-secret").read_text().strip()


def post(body: bytes, signature: str | None) -> requests.Response:
    headers = {"content-type": "application/json"}
    if signature is not None:
        headers["x-signature"] = signature
    url = (HERE / ".api-url").read_text().strip() + "/payments/webhook"
    return requests.post(url, data=body, headers=headers, verify=os.environ.get("AWS_CA_BUNDLE") or True, timeout=15)


def send(payment_id: str, order_id: str, amount: int, *, signature: str | None = None) -> requests.Response:
    body = json.dumps({"paymentId": payment_id, "orderId": order_id, "amount": amount}).encode()
    return post(body, sign(body, secret()) if signature is None else signature)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("payment_id")
    p.add_argument("order_id")
    p.add_argument("amount", type=int)
    p.add_argument("--repeat", type=int, default=1)
    a = p.parse_args()
    for _ in range(a.repeat):
        r = send(a.payment_id, a.order_id, a.amount)
        print(r.status_code, r.text)
