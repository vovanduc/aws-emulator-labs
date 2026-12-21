"""review-starter: a new row in operational-events starts one review workflow.

The execution is named after the event_id. Starting the same name again is not an error here:
the event already has its workflow.
"""
import json
import os

import boto3

SM_ARN = os.environ["STATE_MACHINE_ARN"]
sfn = boto3.client("stepfunctions")


def plain(v):
    """DynamoDB attribute value -> plain JSON value (S, N and L are all the events use)."""
    (kind, val), = v.items()
    return int(val) if kind == "N" else [plain(x) for x in val] if kind == "L" else val


def handler(event, context):
    started = already = 0
    for rec in event["Records"]:
        item = {k: plain(v) for k, v in rec["dynamodb"]["NewImage"].items()}
        try:
            sfn.start_execution(stateMachineArn=SM_ARN, name=item["event_id"], input=json.dumps(item))
            started += 1
        except sfn.exceptions.ExecutionAlreadyExists:
            already += 1
    return {"started": started, "already_started": already}
