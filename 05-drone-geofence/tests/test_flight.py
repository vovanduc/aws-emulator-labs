"""End-to-end test of the drone geofence lab.

Needs a running emulator with the lab deployed:
    source emulator/env.sh PORT && 05-drone-geofence/deploy.sh && .venv/bin/pytest 05-drone-geofence/tests -q
"""
import json
import os
import sys
import time
import uuid
from datetime import datetime, timezone

import boto3
import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import fly  # noqa: E402
import flight  # noqa: E402
import relay  # noqa: E402

TIMEOUT = 60  # seconds to wait for the alerts to arrive


def iso(ts):
    return datetime.fromtimestamp(ts, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def incidents(drone):
    ddb = boto3.client("dynamodb")
    items = ddb.query(TableName="flight-incidents", KeyConditionExpression="droneId = :d",
                      ExpressionAttributeValues={":d": {"S": drone}})["Items"]
    return sorted(({k: v["S"] for k, v in i.items()} for i in items), key=lambda i: i["SampleTime"])


@pytest.fixture(scope="module")
def flown():
    """Fly once, move the positions into the tracker, wait for every alert, then reuse the result."""
    drone = f"drone-{uuid.uuid4().hex[:6]}"
    points = fly.fly(drone)
    relay.relay()
    ddb_items, messages = [], []
    sqs = boto3.client("sqs")
    url = sqs.get_queue_url(QueueName="ops-inbox")["QueueUrl"]
    want_altitude = sum(p["alt_m"] > flight.ALT_LIMIT_M for p in points)
    deadline = time.time() + TIMEOUT
    while time.time() < deadline:
        ddb_items = incidents(drone)
        for m in sqs.receive_message(QueueUrl=url, MaxNumberOfMessages=10, WaitTimeSeconds=1).get("Messages", []):
            body = json.loads(m["Body"])
            if body["droneId"] == drone:
                messages.append(body)
        kinds = [m["alertType"] for m in messages]
        if len(ddb_items) >= 2 and kinds.count("GEOFENCE") >= 2 and kinds.count("ALTITUDE") >= want_altitude:
            break
    # a short extra read: a duplicate would show up here
    for m in sqs.receive_message(QueueUrl=url, MaxNumberOfMessages=10, WaitTimeSeconds=3).get("Messages", []):
        body = json.loads(m["Body"])
        if body["droneId"] == drone:
            messages.append(body)
    return {"drone": drone, "points": points, "incidents": ddb_items, "messages": messages}


def test_exactly_one_enter_then_exit(flown):
    kinds = [i["EventType"] for i in flown["incidents"]]  # sorted by SampleTime
    assert kinds == ["ENTER", "EXIT"], flown["incidents"]
    assert {i["GeofenceId"] for i in flown["incidents"]} == {"DEMO-ZONE"}


def test_altitude_alerts_equal_points_above_limit(flown):
    sent = [p for p in flown["points"] if p["alt_m"] > flight.ALT_LIMIT_M]
    got = [m for m in flown["messages"] if m["alertType"] == "ALTITUDE"]
    assert len(got) == len(sent) > 0
    assert sorted(m["ts"] for m in got) == sorted(p["ts"] for p in sent)


def test_geofence_alerts_reach_ops_inbox_once(flown):
    got = [m for m in flown["messages"] if m["alertType"] == "GEOFENCE"]
    assert sorted(m["eventType"] for m in got) == ["ENTER", "EXIT"]


def test_geofence_sees_the_points_the_tracker_does_not_store(flown):
    """TimeBased filtering: every point is evaluated, about one per 30 s is stored."""
    inside = [p["ts"] for p in flown["points"] if flight.inside_zone(p["lon"], p["lat"])]
    assert flown["incidents"][0]["SampleTime"] == iso(inside[0])  # ENTER at the first sample inside
    history = [pos for page in boto3.client("location").get_paginator("get_device_position_history").paginate(
        TrackerName="drone-fleet", DeviceId=flown["drone"]) for pos in page["DevicePositions"]]
    stored = {int(pos["SampleTime"].timestamp()) for pos in history}
    assert 0 < len(history) < len(flown["points"]) / 5
    assert inside[0] not in stored  # the ENTER sample itself was not stored
