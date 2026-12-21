#!/usr/bin/env python3
"""Answer a pending review: review.py EVENT_ID approve|reject

Reads review-queue. A message for another event goes straight back (visibility timeout 0).
The message for EVENT_ID is deleted only after SendTaskSuccess has worked.
"""
import argparse
import json
import sys
import time

import boto3

DECISION = {"approve": "CONFIRMED", "reject": "REJECTED"}


def decide(event_id, decision, wait=60):
    sqs, sfn = boto3.client("sqs"), boto3.client("stepfunctions")
    queue = sqs.get_queue_url(QueueName="review-queue")["QueueUrl"]
    deadline = time.time() + wait
    while time.time() < deadline:
        for m in sqs.receive_message(QueueUrl=queue, MaxNumberOfMessages=10, WaitTimeSeconds=2).get("Messages", []):
            body = json.loads(m["Body"])
            if body["event_id"] != event_id:
                sqs.change_message_visibility(QueueUrl=queue, ReceiptHandle=m["ReceiptHandle"], VisibilityTimeout=0)
                continue
            sfn.send_task_success(taskToken=body["taskToken"], output=json.dumps({"verification_status": DECISION[decision]}))
            sqs.delete_message(QueueUrl=queue, ReceiptHandle=m["ReceiptHandle"])
            return DECISION[decision]
        time.sleep(0.5)  # only other events' messages were there; look again shortly
    raise TimeoutError(f"no review request for {event_id} within {wait} s")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("event_id")
    p.add_argument("decision", choices=DECISION)
    p.add_argument("--wait", type=int, default=60, help="seconds to wait for the request (default 60)")
    a = p.parse_args()
    try:
        print(f"{a.event_id} -> {decide(a.event_id, a.decision, a.wait)}")
    except Exception as e:
        sys.exit(f"review failed: {e}")
