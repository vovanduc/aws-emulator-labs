"""settle-event: a human confirmed the event, so compute the estimated cost and store it.

Cost is a lab assumption: duration_seconds / 3600 hours x affected workers x HOURLY_RATE_VND, whole VND, rounded down.
It is written only while the event is still PENDING.
"""
import os

import boto3

HOURLY_RATE_VND = int(os.environ.get("HOURLY_RATE_VND", "80000"))
db = boto3.client("dynamodb")


def handler(event, context):
    cost = event["duration_seconds"] * event["affected_workers"] * HOURLY_RATE_VND // 3600
    try:
        db.update_item(
            TableName=os.environ.get("EVENTS_TABLE", "operational-events"), Key={"event_id": {"S": event["event_id"]}},
            UpdateExpression="SET verification_status = :c, estimated_cost = :cost, currency = :vnd",
            ConditionExpression="attribute_exists(event_id) AND verification_status = :p",
            ExpressionAttributeValues={":c": {"S": "CONFIRMED"}, ":p": {"S": "PENDING"}, ":vnd": {"S": "VND"},
                                       ":cost": {"N": str(cost)}})
    except db.exceptions.ConditionalCheckFailedException:
        return {"settled": False}  # already settled
    return {"settled": True, "estimated_cost": cost}
