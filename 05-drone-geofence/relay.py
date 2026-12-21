"""Move the telemetry points the IoT rule `track_position` put into SQS `position-feed` into the tracker.

On the emulator the IoT rule action "location" does nothing and the Lambda boto3 has no Location
client, so this script (it runs on your machine, not in the emulator) plays the role of that action.
Usage: python relay.py
"""
import json
import time

import boto3

TRACKER = "drone-fleet"
QUEUE = "position-feed"


def relay(quiet_polls=2):
    """Read until the queue stays empty for `quiet_polls` polls, then update the tracker in `ts` order.

    SQS standard queues and IoT rules give no ordering guarantee, and the geofence compares each
    position with the previous one, so the points are sorted by ts before they are sent.
    Returns the number of positions sent.
    """
    sqs, geo = boto3.client("sqs"), boto3.client("location")
    url = sqs.get_queue_url(QueueName=QUEUE)["QueueUrl"]
    msgs, empty = [], 0
    while empty < quiet_polls:
        got = sqs.receive_message(QueueUrl=url, MaxNumberOfMessages=10, WaitTimeSeconds=1,
                                  VisibilityTimeout=300).get("Messages", [])
        empty = 0 if got else empty + 1
        msgs += got
    points = sorted(((json.loads(m["Body"]), m["ReceiptHandle"]) for m in msgs), key=lambda x: x[0]["ts"])
    for body, _ in points:
        geo.batch_update_device_position(TrackerName=TRACKER, Updates=[{
            "DeviceId": body["droneId"], "Position": [body["lon"], body["lat"]], "SampleTime": body["ts"]}])
    for i in range(0, len(points), 10):
        sqs.delete_message_batch(QueueUrl=url, Entries=[
            {"Id": str(n), "ReceiptHandle": h} for n, (_, h) in enumerate(points[i:i + 10])])
    return len(points)


if __name__ == "__main__":
    t0 = time.time()
    print(f"sent {relay()} positions to tracker {TRACKER} in {time.time() - t0:.1f} s")
