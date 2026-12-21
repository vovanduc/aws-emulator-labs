"""End-to-end test of the evidence pipeline. The tests run in file order and share one set of events.

Needs a running emulator with the pipeline deployed (DWELL_SECONDS and MAX_GAP_SECONDS at their defaults):
    source emulator/env.sh PORT && 07-evidence-pipeline/deploy.sh && .venv/bin/pytest 07-evidence-pipeline/tests -q
"""
import hashlib
import json
import subprocess
import sys
import time
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path

import boto3
import pytest
from boto3.dynamodb.types import TypeDeserializer
from botocore.exceptions import ClientError

LAB = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(LAB))
import camera_sim  # noqa: E402

TIMEOUT = 60  # seconds to wait for any asynchronous step
RETENTION = 120  # seconds the test clips stay locked; the tests that touch them finish well inside this
HOURLY_RATE_VND = 80000

db, sfn, sqs, s3, lam = (boto3.client(n) for n in ("dynamodb", "stepfunctions", "sqs", "s3", "lambda"))
ACCOUNT = boto3.client("sts").get_caller_identity()["Account"]
SM_ARN = f"arn:aws:states:{boto3.session.Session().region_name}:{ACCOUNT}:stateMachine:verify-event"


def wait_until(check, what):
    deadline, seen = time.time() + TIMEOUT, None
    while time.time() < deadline:
        seen = check()
        if seen:
            return seen
        time.sleep(0.5)
    pytest.fail(f"timed out after {TIMEOUT} s waiting for {what}")


def events_for(resource):
    items = db.scan(TableName="operational-events", FilterExpression="resource_id = :r",
                    ExpressionAttributeValues={":r": {"S": resource}})["Items"]
    return [{k: TypeDeserializer().deserialize(v) for k, v in i.items()} for i in items]


def only_event(resource):
    found = events_for(resource)
    assert len(found) == 1, f"{resource}: {len(found)} events"
    return found[0]


def duplicates_skipped():
    """How many times dwell-engine logged that an event already existed (the log lines of every run so far)."""
    pages = boto3.client("logs").get_paginator("filter_log_events").paginate(
        logGroupName="/aws/lambda/dwell-engine", filterPattern='"already exists, skipped"')
    return sum(len(p["events"]) for p in pages)


def executions():
    return sorted(e["name"] for e in sfn.list_executions(stateMachineArn=SM_ARN)["executions"])


def execution(event_id):
    return sfn.describe_execution(executionArn=SM_ARN.replace(":stateMachine:", ":execution:") + ":" + event_id)


def review(event_id, decision):
    out = subprocess.run([sys.executable, str(LAB / "review.py"), event_id, decision], capture_output=True, text=True, check=True)
    return out.stdout.strip()


def wait_for_event(resource):
    return wait_until(lambda: events_for(resource) or None, f"an event for {resource}")[0]


def wait_for_status(event_id, status):
    def check():
        item = db.get_item(TableName="operational-events", Key={"event_id": {"S": event_id}}, ConsistentRead=True)["Item"]
        return {k: TypeDeserializer().deserialize(v) for k, v in item.items()} if item["verification_status"]["S"] == status else None
    return wait_until(check, f"{event_id} to become {status}")


@pytest.fixture(scope="module")
def run():
    """Send four crane scenarios once. 'short' goes first: one shard keeps order, so once the last long event exists
    the short scenario's records have been processed too."""
    tag = uuid.uuid4().hex[:6]
    start = (datetime.now(timezone.utc) - timedelta(hours=3)).replace(second=0, microsecond=0)
    plan = [("short", "idle-short"), ("approve", "idle-hour"), ("reject", "idle-hour"), ("invalid", "idle-hour")]
    out = {}
    for i, (name, scenario) in enumerate(plan):
        resource, begin = f"crane-{tag}-{name}", start + timedelta(minutes=i)
        records = camera_sim.build(scenario, begin, resource=resource, workers=2)
        clip = camera_sim.upload_clip("CAM-07", resource, begin, RETENTION)
        records[-1]["clip"] = clip
        camera_sim.send(records)
        out[name] = {"resource": resource, "start": begin, "records": records, "clip": clip}
    for name in ("approve", "reject", "invalid"):
        out[name]["event"] = wait_for_event(out[name]["resource"])
    return out


def test_idle_hour_creates_exactly_one_event(run):
    a = run["approve"]
    event = only_event(a["resource"])
    started = a["start"].strftime("%Y-%m-%dT%H:%M:%SZ")
    assert event["event_id"] == "EVT-" + hashlib.sha256(f"SITE-A|ZONE-3|{a['resource']}|{started}".encode()).hexdigest()[:16]
    assert event["event_type"] == "RESOURCE_WAIT"
    assert event["duration_seconds"] == 3600
    assert event["started_at"] == started
    assert event["affected_workers"] == 3  # the largest workers_nearby in the span
    assert event["evidence_ids"] == [a["clip"]]
    assert event["verification_status"] == "PENDING"
    assert "estimated_cost" not in event  # nothing is priced before a human confirms


def test_idle_shorter_than_the_threshold_creates_no_event(run):
    assert events_for(run["short"]["resource"]) == []
    state = db.get_item(TableName="dwell-state", Key={"resource": {"S": f"SITE-A/{run['short']['resource']}"}}, ConsistentRead=True)
    assert "Item" not in state  # the span ended with the MOVING record


def test_the_evidence_version_cannot_be_deleted_before_retention_ends(run):
    bucket, rest = run["approve"]["clip"].split("/", 1)
    key, version = rest.split("#")
    retain_until = s3.get_object_retention(Bucket=bucket, Key=key, VersionId=version)["Retention"]["RetainUntilDate"]
    assert retain_until > datetime.now(timezone.utc), "retention is over already; run the tests again"
    with pytest.raises(ClientError) as denied:
        s3.delete_object(Bucket=bucket, Key=key, VersionId=version)
    assert denied.value.response["Error"]["Code"] == "AccessDenied"
    with pytest.raises(ClientError) as shorter:  # COMPLIANCE: nobody can shorten the period
        s3.put_object_retention(Bucket=bucket, Key=key, VersionId=version, Retention={
            "Mode": "COMPLIANCE", "RetainUntilDate": datetime.now(timezone.utc) + timedelta(seconds=5)})
    assert shorter.value.response["Error"]["Code"] == "AccessDenied"
    assert s3.head_object(Bucket=bucket, Key=key, VersionId=version)["ObjectLockMode"] == "COMPLIANCE"


def test_approve_confirms_and_prices_the_event(run):
    event = run["approve"]["event"]
    assert review(event["event_id"], "approve") == f"{event['event_id']} -> CONFIRMED"
    done = wait_for_status(event["event_id"], "CONFIRMED")
    assert done["estimated_cost"] == 3600 / 3600 * 3 * HOURLY_RATE_VND == 240000
    assert done["currency"] == "VND" and str(done["estimated_cost"]) == "240000"  # whole VND, no decimals
    assert wait_until(lambda: execution(event["event_id"])["status"] == "SUCCEEDED" or None, "the execution to succeed")


def test_reject_marks_the_event_and_adds_no_cost(run):
    event = run["reject"]["event"]
    review(event["event_id"], "reject")
    done = wait_for_status(event["event_id"], "REJECTED")
    assert "estimated_cost" not in done and "currency" not in done
    assert wait_until(lambda: execution(event["event_id"])["status"] == "SUCCEEDED" or None, "the execution to succeed")


def test_an_unknown_review_answer_fails_the_workflow_and_leaves_the_event_pending(run):
    event = run["invalid"]["event"]

    def take_token():
        for m in sqs.receive_message(QueueUrl=sqs.get_queue_url(QueueName="review-queue")["QueueUrl"], MaxNumberOfMessages=10,
                                     WaitTimeSeconds=2).get("Messages", []):
            body = json.loads(m["Body"])
            if body["event_id"] == event["event_id"]:
                return body["taskToken"]
    sfn.send_task_success(taskToken=wait_until(take_token, "the review request"), output=json.dumps({"verification_status": "MAYBE"}))
    failed = wait_until(lambda: (e := execution(event["event_id"]))["status"] == "FAILED" and e or None, "the execution to fail")
    assert failed["error"] == "InvalidReviewDecision"
    assert only_event(run["invalid"]["resource"])["verification_status"] == "PENDING"


def test_sending_the_same_payloads_again_creates_no_second_event(run):
    before_dups, before_runs = duplicates_skipped(), executions()
    camera_sim.send(run["approve"]["records"])  # byte-identical records, same clip reference
    wait_until(lambda: duplicates_skipped() == before_dups + 1, "the engine to skip the duplicate")
    a = run["approve"]
    assert len(events_for(a["resource"])) == 1
    assert wait_for_status(a["event"]["event_id"], "CONFIRMED")["estimated_cost"] == 240000  # a replay never resets a decision
    assert executions() == before_runs


def test_records_redelivered_from_trim_horizon_create_no_second_event(run):
    """Delete the mapping and create a new one at TRIM_HORIZON: Kinesis delivers every record again."""
    before_dups, before_runs = duplicates_skipped(), executions()
    old = lam.list_event_source_mappings(FunctionName="dwell-engine")["EventSourceMappings"][0]
    lam.delete_event_source_mapping(UUID=old["UUID"])
    wait_until(lambda: not lam.list_event_source_mappings(FunctionName="dwell-engine")["EventSourceMappings"], "the old mapping to go")
    new = lam.create_event_source_mapping(FunctionName="dwell-engine", EventSourceArn=old["EventSourceArn"],
                                          StartingPosition="TRIM_HORIZON", BatchSize=100)
    wait_until(lambda: lam.get_event_source_mapping(UUID=new["UUID"])["State"] == "Enabled", "the new mapping")
    # this run put 4 closing records on the stream: approve twice, reject, invalid
    wait_until(lambda: duplicates_skipped() >= before_dups + 4, "the redelivered records to be processed")
    for name in ("approve", "reject", "invalid"):
        assert len(events_for(run[name]["resource"])) == 1
    assert events_for(run["short"]["resource"]) == []
    assert wait_for_status(run["approve"]["event"]["event_id"], "CONFIRMED")["estimated_cost"] == 240000
    assert wait_for_status(run["reject"]["event"]["event_id"], "REJECTED")
    assert executions() == before_runs


def test_review_starter_does_not_start_a_second_execution(run):
    """Deliver an INSERT record for an event that already has a workflow, as DynamoDB Streams may do again."""
    event = run["approve"]["event"]
    item = db.get_item(TableName="operational-events", Key={"event_id": {"S": event["event_id"]}})["Item"]
    before = executions()
    out = json.loads(lam.invoke(FunctionName="review-starter", Payload=json.dumps(
        {"Records": [{"eventName": "INSERT", "dynamodb": {"NewImage": item}}]}))["Payload"].read())
    assert out == {"started": 0, "already_started": 1}  # the execution is closed, so StartExecution says ExecutionAlreadyExists
    assert executions() == before
    assert before.count(event["event_id"]) == 1
