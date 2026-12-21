"""What does the tracker's default position filtering (TimeBased) do on the emulator?

Flies one drone, relays the positions, then prints what the tracker stored and what the geofence saw.
Usage: python filtering-check.py   (lab deployed, emulator env sourced)
"""
import time
import uuid
from datetime import datetime, timezone

import boto3

import fly
import flight
import relay

geo = boto3.client("location")
print("tracker PositionFiltering:", geo.describe_tracker(TrackerName="drone-fleet").get("PositionFiltering"))

drone = f"drone-{uuid.uuid4().hex[:6]}"
points = fly.fly(drone)
relay.relay()
time.sleep(5)  # let the geofence events reach the Lambda

history = [p for page in geo.get_paginator("get_device_position_history").paginate(TrackerName="drone-fleet", DeviceId=drone)
           for p in page["DevicePositions"]]
stored = sorted(int(p["SampleTime"].timestamp()) for p in history)
print(f"points sent: {len(points)} (one per {flight.STEP_S} s, {points[-1]['ts'] - points[0]['ts']} s of flight)")
print(f"points stored in the tracker history: {len(stored)}")
print("seconds between stored points:", [b - a for a, b in zip(stored, stored[1:])])
inside = [p["ts"] for p in points if flight.inside_zone(p["lon"], p["lat"])]
print(f"points inside DEMO-ZONE: {len(inside)}, stored among them: {len([t for t in stored if t in set(inside)])}")

ddb = boto3.client("dynamodb")
items = ddb.query(TableName="flight-incidents", KeyConditionExpression="droneId = :d",
                  ExpressionAttributeValues={":d": {"S": drone}})["Items"]
for i in sorted(items, key=lambda i: i["SampleTime"]["S"]):
    t = int(datetime.strptime(i["SampleTime"]["S"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc).timestamp())
    print(f"{i['EventType']['S']:5} SampleTime {i['SampleTime']['S']}  offset in flight {t - points[0]['ts']:3d} s  "
          f"stored in history: {t in set(stored)}")
print(f"first point inside: offset {inside[0] - points[0]['ts']} s, first point after the zone: offset "
      f"{next(p['ts'] for p in points if p['ts'] > inside[-1]) - points[0]['ts']} s")
