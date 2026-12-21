"""dwell-engine: turn Kinesis observations into RESOURCE_WAIT events.

One resource stays IDLE in one zone for at least DWELL_SECONDS, then moves: one event.
Kinesis delivers a record at least once, so the same records can arrive again. The event_id is a
hash of site, zone, resource and start time, and the event is written with attribute_not_exists,
so a second arrival of the same span changes nothing.
"""
import base64
import hashlib
import json
import os
from datetime import datetime

import boto3

STATE, EVENTS = os.environ.get("STATE_TABLE", "dwell-state"), os.environ.get("EVENTS_TABLE", "operational-events")
DWELL_SECONDS = int(os.environ.get("DWELL_SECONDS", "600"))
MAX_GAP_SECONDS = int(os.environ.get("MAX_GAP_SECONDS", "120"))  # a longer silence ends the span
db = boto3.client("dynamodb")


def epoch(ts):
    return int(datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp())


def event_id(site, zone, resource, started_at):
    return "EVT-" + hashlib.sha256(f"{site}|{zone}|{resource}|{started_at}".encode()).hexdigest()[:16]


def load_span(key):
    item = db.get_item(TableName=STATE, Key={"resource": {"S": key}}, ConsistentRead=True).get("Item")
    if not item:
        return None
    return {"zone_id": item["zone_id"]["S"], "started_at": item["started_at"]["S"], "started": int(item["started"]["N"]),
            "last_seen": int(item["last_seen"]["N"]), "workers": int(item["workers"]["N"]),
            "clips": [c["S"] for c in item["clips"]["L"]]}


def save_span(key, s):
    db.put_item(TableName=STATE, Item={
        "resource": {"S": key}, "zone_id": {"S": s["zone_id"]}, "started_at": {"S": s["started_at"]},
        "started": {"N": str(s["started"])}, "last_seen": {"N": str(s["last_seen"])}, "workers": {"N": str(s["workers"])},
        "clips": {"L": [{"S": c} for c in s["clips"]]}})


def clear_span(key):
    db.delete_item(TableName=STATE, Key={"resource": {"S": key}})


def continues(span, r, t):
    """Same zone, not older than the span's start, and not silent for longer than MAX_GAP_SECONDS."""
    return span and span["zone_id"] == r["zone_id"] and span["started"] <= t <= span["last_seen"] + MAX_GAP_SECONDS


def idle(key, r, t):
    span = load_span(key)
    if continues(span, r, t):
        span["last_seen"] = max(span["last_seen"], t)
        span["workers"] = max(span["workers"], r["workers_nearby"])
        span["clips"] += [c for c in [r.get("clip")] if c and c not in span["clips"]]
    else:  # first observation, new zone, or a gap: a new span starts here
        span = {"zone_id": r["zone_id"], "started_at": r["ts"], "started": t, "last_seen": t,
                "workers": r["workers_nearby"], "clips": [r["clip"]] if r.get("clip") else []}
    save_span(key, span)


def moving(key, r, t):
    span = load_span(key)
    if not span:
        return
    duration = t - span["started"]
    if not continues(span, r, t) or duration < DWELL_SECONDS:
        return clear_span(key)
    clips = span["clips"] + [c for c in [r.get("clip")] if c and c not in span["clips"]]
    eid = event_id(r["site_id"], span["zone_id"], r["resource_id"], span["started_at"])
    event = {"event_id": {"S": eid}, "site_id": {"S": r["site_id"]}, "zone_id": {"S": span["zone_id"]},
             "event_type": {"S": "RESOURCE_WAIT"}, "resource_type": {"S": r["resource_type"]},
             "resource_id": {"S": r["resource_id"]}, "started_at": {"S": span["started_at"]}, "ended_at": {"S": r["ts"]},
             "duration_seconds": {"N": str(duration)}, "affected_workers": {"N": str(span["workers"])},
             "evidence_ids": {"L": [{"S": c} for c in clips]}, "verification_status": {"S": "PENDING"}}
    try:  # close the span and create the event together, or neither
        db.transact_write_items(TransactItems=[
            {"Put": {"TableName": EVENTS, "Item": event, "ConditionExpression": "attribute_not_exists(event_id)"}},
            {"Delete": {"TableName": STATE, "Key": {"resource": {"S": key}}}}])
        print(f"event {eid} created, {duration} s")
    except db.exceptions.TransactionCanceledException as e:
        if e.response["CancellationReasons"][0]["Code"] != "ConditionalCheckFailed":
            raise
        # expected: this span already produced its event (a replay). Nothing was written, so drop the span ourselves.
        clear_span(key)
        print(f"event {eid} already exists, skipped")


def handler(event, context):
    for rec in event["Records"]:
        try:
            r = json.loads(base64.b64decode(rec["kinesis"]["data"]))
            key, t = f"{r['site_id']}/{r['resource_id']}", epoch(r["ts"])
        except (ValueError, KeyError, TypeError):
            print("skipped a malformed record")  # a poison record would otherwise block the shard
            continue
        (idle if r.get("state") == "IDLE" else moving)(key, r, t)
    return {"records": len(event["Records"])}
