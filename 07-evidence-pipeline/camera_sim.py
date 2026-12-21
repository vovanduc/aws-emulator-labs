#!/usr/bin/env python3
"""Synthetic camera: sends detection records to Kinesis and uploads one locked clip.

    camera_sim.py idle-hour    a crane idle for 3600 s, then moving      -> one event
    camera_sim.py idle-short   a crane idle for 300 s, then moving       -> no event (below DWELL_SECONDS)

Timestamps are synthetic: the script does not wait, it just stamps one observation every 60 s.
The clip is a few seconds of ffmpeg test video, uploaded with COMPLIANCE Object Lock.
"""
import argparse
import json
import os
import subprocess
import tempfile
from datetime import datetime, timedelta, timezone

import boto3

STEP = 60  # seconds between observations
IDLE_SECONDS = {"idle-hour": 3600, "idle-short": 300}


def iso(dt):
    return dt.strftime("%Y-%m-%dT%H:%M:%SZ")


def build(scenario, start, camera="CAM-07", site="SITE-A", zone="ZONE-3", resource="crane-01", workers=2):
    """IDLE every 60 s for the scenario's length, one observation with a worker more, then the crane moves."""
    idle = IDLE_SECONDS[scenario]
    base = {"camera_id": camera, "site_id": site, "zone_id": zone, "resource_type": "CRANE", "resource_id": resource}
    records = [{**base, "ts": iso(start + timedelta(seconds=s)), "track_id": f"trk-{s // STEP:04d}", "state": "IDLE",
                "workers_nearby": workers + (1 if s == idle // 2 else 0)} for s in range(0, idle, STEP)]
    records.append({**base, "ts": iso(start + timedelta(seconds=idle)), "track_id": "trk-move", "state": "MOVING",
                    "workers_nearby": workers})
    return records


def upload_clip(camera, resource, start, retention):
    """Upload a synthetic clip with a COMPLIANCE lock; return 'bucket/key#versionId'."""
    s3 = boto3.client("s3")
    bucket = os.environ.get("EVIDENCE_BUCKET") or f"evidence-{boto3.client('sts').get_caller_identity()['Account']}"
    key = f"clips/{camera}-{resource}-{start.strftime('%Y%m%dT%H%M%SZ')}.mp4"
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "clip.mp4")
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc=duration=3:size=320x240:rate=10",
                        "-pix_fmt", "yuv420p", path], check=True)
        with open(path, "rb") as f:
            version = s3.put_object(Bucket=bucket, Key=key, Body=f, ObjectLockMode="COMPLIANCE",
                                    ObjectLockRetainUntilDate=datetime.now(timezone.utc) + timedelta(seconds=retention))["VersionId"]
    return f"{bucket}/{key}#{version}"


def send(records):
    """PutRecord one by one: the partition key is site/resource, so one resource stays in order."""
    kinesis = boto3.client("kinesis")
    for r in records:
        kinesis.put_record(StreamName="detections", Data=json.dumps(r).encode(), PartitionKey=f"{r['site_id']}/{r['resource_id']}")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("scenario", choices=IDLE_SECONDS)
    p.add_argument("--resource", default="crane-01")
    p.add_argument("--workers", type=int, default=2, help="workers_nearby; one observation reports one more")
    p.add_argument("--start", help="first observation, UTC ISO (default: 3 hours ago, to the minute)")
    p.add_argument("--retention", type=int, default=60, help="seconds the clip stays locked (default 60)")
    a = p.parse_args()
    start = (datetime.fromisoformat(a.start.replace("Z", "+00:00")) if a.start
             else (datetime.now(timezone.utc) - timedelta(hours=3)).replace(second=0, microsecond=0))
    clip = upload_clip("CAM-07", a.resource, start, a.retention)
    records = build(a.scenario, start, resource=a.resource, workers=a.workers)
    records[-1]["clip"] = clip  # the camera attaches the clip to the observation that ends the idle period
    send(records)
    print(f"clip     {clip}  (locked {a.retention} s)")
    print(f"sent     {len(records)} records, {records[0]['ts']} .. {records[-1]['ts']}, resource {a.resource}")


if __name__ == "__main__":
    main()
