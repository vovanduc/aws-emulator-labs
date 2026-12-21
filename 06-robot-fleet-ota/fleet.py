"""Shared helpers for the robot fleet: clients, names, shadow access, reset."""
import json

import boto3
from botocore.exceptions import ClientError

THINGS = [f"duck-0{i}" for i in range(1, 6)]
GROUP = "ducks"
INITIAL_POLICY = "walk-v1"
BATTERY = dict(zip(THINGS, [92, 88, 75, 64, 51]))  # fixed, so the tables look the same on every run

iot = boto3.client("iot")
shadows = boto3.client("iot-data")
jobs = boto3.client("iot-jobs-data")
s3 = boto3.client("s3")
ACCOUNT = boto3.client("sts").get_caller_identity()["Account"]
BUCKET = f"robot-policies-{ACCOUNT}"


def get_state(thing):
    """The classic shadow's state: {reported, desired, delta}, with missing sections left out."""
    try:
        return json.loads(shadows.get_thing_shadow(thingName=thing)["payload"].read())["state"]
    except ClientError as e:
        if e.response["Error"]["Code"] == "ResourceNotFoundException":
            return {}
        raise


def put_state(thing, **state):
    shadows.update_thing_shadow(thingName=thing, payload=json.dumps({"state": state}))


def seed(policy=INITIAL_POLICY):
    """Every robot reports `policy` (walk-v1 unless told otherwise), with no desired state."""
    for t in THINGS:
        try:
            shadows.delete_thing_shadow(thingName=t)
        except ClientError:
            pass  # no shadow yet
        put_state(t, reported={"policy": policy, "battery_pct": BATTERY[t]})


def delete_rollout_jobs():
    for page in iot.get_paginator("list_jobs").paginate():
        for j in page["jobs"]:
            if j["jobId"].startswith(("rollout-", "restore-")):
                iot.delete_job(jobId=j["jobId"], force=True)


def reset():
    delete_rollout_jobs()
    seed()
