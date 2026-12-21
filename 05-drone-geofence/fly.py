"""Replay the synthetic flight: publish every point of flight.py to drones/DRONE_ID/telemetry.

Usage: python fly.py DRONE_ID [--start-ts EPOCH_SECONDS]
The points are published as fast as the emulator takes them; `ts` still advances 2 s per point.
By default the flight ends "now", so the last sample is not in the future.
"""
import argparse
import json
import time

import boto3

import flight


def fly(drone_id, start_ts=None):
    points = flight.generate(0)
    if start_ts is None:
        start_ts = int(time.time()) - points[-1]["ts"]
    points = flight.generate(start_ts)
    data = boto3.client("iot-data")
    for p in points:
        data.publish(topic=f"drones/{drone_id}/telemetry", qos=1, payload=json.dumps(p))
    return points


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("drone_id")
    ap.add_argument("--start-ts", type=int)
    a = ap.parse_args()
    t0 = time.time()
    pts = fly(a.drone_id, a.start_ts)
    print(f"published {len(pts)} points for {a.drone_id} in {time.time() - t0:.1f} s "
          f"(ts {pts[0]['ts']}..{pts[-1]['ts']})")
