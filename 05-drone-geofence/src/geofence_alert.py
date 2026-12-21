"""EventBridge 'Location Geofence Event' -> DynamoDB flight-incidents + SNS drone-alerts."""
import json
import os

import boto3

TABLE = os.environ["TABLE_NAME"]
TOPIC_ARN = os.environ["TOPIC_ARN"]
ddb = boto3.client("dynamodb")
sns = boto3.client("sns")


def handle_event(event):
    d = event["detail"]
    # The EventBridge event id makes the item key: a re-delivery overwrites the same item.
    ddb.put_item(TableName=TABLE, Item={
        "droneId": {"S": d["DeviceId"]},
        "eventId": {"S": event["id"]},
        "EventType": {"S": d["EventType"]},
        "GeofenceId": {"S": d["GeofenceId"]},
        "SampleTime": {"S": d["SampleTime"]},
    })
    sns.publish(TopicArn=TOPIC_ARN, Message=json.dumps({
        "alertType": "GEOFENCE", "droneId": d["DeviceId"], "eventType": d["EventType"],
        "geofenceId": d["GeofenceId"], "sampleTime": d["SampleTime"]}))


def handler(event, context):
    handle_event(event)
    return {"ok": True}
