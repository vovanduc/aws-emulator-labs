"""Payment webhook lab: signature, the happy path, and the three sources of duplicates in both modes.

Needs a running emulator with the lab deployed:
    source emulator/env.sh PORT && 08-payment-webhook/deploy.sh && .venv/bin/pytest 08-payment-webhook/tests -q
"""
import base64
import json

import pytest

import gateway
import lab


def wait_credited(customer, payment_id, mode="fixed"):
    lab.wait(f"points for {payment_id}", lambda: lab.entry(customer, payment_id, mode), 15)


def test_missing_signature_401(run_id):
    body = json.dumps({"paymentId": f"p-{run_id}", "orderId": "o-1", "amount": 1000}).encode()
    assert gateway.post(body, None).status_code == 401


def test_wrong_signature_401(run_id):
    assert gateway.send(f"p-{run_id}", "o-1", 1000, signature="sha256=" + "0" * 64).status_code == 401


def test_tampered_body_401(run_id):
    body = json.dumps({"paymentId": f"p-{run_id}", "orderId": "o-1", "amount": 1000}).encode()
    assert gateway.post(body + b" ", gateway.sign(body, gateway.secret())).status_code == 401


@pytest.mark.parametrize("body", [
    {"paymentId": "p", "orderId": "o-1"},
    {"paymentId": "p", "orderId": "o-1", "amount": 0},
    {"paymentId": "p", "orderId": "o-1", "amount": "100"},
])
def test_bad_body_400(body):
    raw = json.dumps(body).encode()
    r = gateway.post(raw, gateway.sign(raw, gateway.secret()))
    assert r.status_code == 400 and r.json()["message"]


def test_unicode_body_signed_on_raw_bytes_202(run_id):
    lab.set_mode("fixed")
    raw = json.dumps({"paymentId": f"u-{run_id}", "orderId": "o-1", "amount": 10000, "name": "Nguyễn Thị Ánh"},
                     ensure_ascii=False).encode()
    assert gateway.post(raw, gateway.sign(raw, gateway.secret())).status_code == 202
    wait_credited("c-1", f"u-{run_id}")


def test_receiver_accepts_plain_and_base64_events(run_id):
    lab.set_mode("fixed")
    for encoded in (False, True):
        payment_id = f"e-{int(encoded)}-{run_id}"
        raw = json.dumps({"paymentId": payment_id, "orderId": "o-1", "amount": 10000, "name": "Đặng Hữu Phước"},
                         ensure_ascii=False).encode()
        event = {"headers": {"x-signature": gateway.sign(raw, gateway.secret())}, "isBase64Encoded": encoded,
                 "body": base64.b64encode(raw).decode() if encoded else raw.decode()}
        out = lab.lam.invoke(FunctionName="wh-receiver", Payload=json.dumps(event))
        assert "FunctionError" not in out
        assert json.loads(out["Payload"].read())["statusCode"] == 202
        wait_credited("c-1", payment_id)


def test_paid_and_points_credited(run_id):
    lab.set_mode("fixed")
    lab.reset_order("o-1")
    before = lab.points("c-1", "fixed")
    lab.deliver(f"p-1-{run_id}", "o-1", 250000)
    lab.wait("o-1 PAID", lambda: lab.order_status("o-1") == "PAID", 15)
    wait_credited("c-1", f"p-1-{run_id}")
    assert lab.points("c-1", "fixed") - before == 25


def test_two_payments_same_order_credit_twice(run_id):
    lab.set_mode("fixed")
    before = lab.points("c-1", "fixed")
    for payment_id in (f"p-2a-{run_id}", f"p-2b-{run_id}"):
        lab.deliver(payment_id, "o-2", 100000)
        wait_credited("c-1", payment_id)
    assert lab.points("c-1", "fixed") - before == 20


# 1. the gateway sends again

@pytest.mark.parametrize("mode", ["naive", "fixed"])
def test_gateway_retry(mode, run_id):
    result = lab.gateway_retry(mode, run_id)
    print(mode, result)
    if mode == "fixed":  # naive usually gets sequential retries right; record it, do not promise it
        assert result["points"] == 12
        assert lab.entry("c-1", result["payment_id"], "fixed")


def test_late_retry_fixed(run_id):
    lab.set_mode("fixed")
    payment_id = f"p-late-{run_id}"
    lab.deliver(payment_id, "o-1", 250000)
    wait_credited("c-1", payment_id)
    lab.wait_queue_empty()
    before = lab.points("c-1", "fixed")
    lab.deliver(payment_id, "o-1", 250000)
    lab.wait("second run", lambda: len(lab.runs(payment_id)) >= 2)
    lab.wait_queue_empty()
    assert lab.points("c-1", "fixed") == before


# 2. one bad message sends the batch back

def test_batch_naive(run_id):
    result = lab.batch("naive", run_id)
    lab.print_batch(result)
    assert result["bad"] in result["dead"]
    lost = [r for r in result["table"] if r["dlq"] and not r["credited"] and r["payment_id"] != result["bad"]]
    assert lost, "expected at least one good payment in the DLQ without points"
    assert result["points"] < 9


def test_batch_fixed(run_id):
    result = lab.batch("fixed", run_id)
    lab.print_batch(result)
    assert result["dead"] == {result["bad"]}
    good = [r for r in result["table"] if r["payment_id"] != result["bad"]]
    assert all(r["credited"] and r["runs"] >= 1 for r in good)
    assert result["points"] == 9


@pytest.mark.parametrize("mode", ["naive", "fixed"])
def test_handler_with_the_bad_record_fourth(mode, run_id):
    """Same loop as above, but the order inside the event is fixed by the test, not by SQS."""
    lab.set_mode(mode)
    ids = [f"h-{i}-{run_id}" for i in range(10)]
    records = [lab.record(p, "o-404" if i == 3 else "o-4", 10000, f"m{i}-{run_id}") for i, p in enumerate(ids)]
    error, payload = lab.invoke_worker(records)
    credited = [lab.entry("c-2", p, mode) is not None for p in ids]
    if mode == "naive":
        assert error
        assert credited == [True] * 3 + [False] * 7
    else:
        assert error is None
        assert payload == {"batchItemFailures": [{"itemIdentifier": f"m3-{run_id}"}]}
        assert credited == [True] * 3 + [False] + [True] * 6


# 3. check, then write

def test_race_naive(run_id):
    result = lab.race("naive", run_id)
    assert result["points"] == 20  # one payment, credited twice


def test_race_fixed(run_id):
    result = lab.race("fixed", run_id)
    assert result["points"] == 10
    lines = lambda: lab.boto3.client("logs").filter_log_events(  # noqa: E731
        logGroupName="/aws/lambda/wh-worker",
        filterPattern=f'"duplicate payment skipped paymentId={result["payment_id"]}"')["events"]
    assert len(lab.wait("the skip log line", lines)) == 1


# the two writes are not atomic

def test_crash_between_writes_fixed(run_id):
    payment_id = f"c-{run_id}"
    lab.set_mode("fixed", crash=payment_id)
    lab.reset_order("o-1")
    before = lab.points("c-1", "fixed")
    lab.deliver(payment_id, "o-1", 250000)
    lab.wait("points after the redelivery", lambda: lab.entry("c-1", payment_id, "fixed"), 60)
    lab.wait_queue_empty()
    assert any(r["runId"]["S"] == "CRASHED" for r in lab.rows(payment_id))
    assert len(lab.runs(payment_id)) >= 2
    assert lab.order_status("o-1") == "PAID"
    assert lab.points("c-1", "fixed") - before == 25
    lab.set_mode("fixed")
