"""Part of behavior-checks.sh: what the mapping does with concurrency. Observations only, nothing is asserted."""
import io
import json
import time
import zipfile
from concurrent.futures import ThreadPoolExecutor

import boto3

import lab

SLEEPER = '''
import time
def handler(event, context):
    start = time.time()
    time.sleep(1)
    print("SPAN", start, time.time(), len(event["Records"]))
'''
iam, logs = boto3.client("iam"), boto3.client("logs")


def peak(spans):
    now = top = 0
    for _, delta in sorted([(a, 1) for a, _ in spans] + [(b, -1) for _, b in spans]):
        now += delta
        top = max(top, now)
    return top


def sleeper_events(group):
    try:
        found = logs.filter_log_events(logGroupName=group, filterPattern="SPAN")["events"]
    except logs.exceptions.ResourceNotFoundException:
        return []
    return [e["message"].split()[1:] for e in found]


def overlap(batch_size, tag):
    name = f"wh-bc-sleep-{tag}"
    zipped = io.BytesIO()
    with zipfile.ZipFile(zipped, "w") as z:
        z.writestr("index.py", SLEEPER)
    role = iam.create_role(RoleName=name, AssumeRolePolicyDocument=json.dumps({"Version": "2012-10-17", "Statement": [
        {"Effect": "Allow", "Principal": {"Service": "lambda.amazonaws.com"}, "Action": "sts:AssumeRole"}]}))["Role"]["Arn"]
    iam.put_role_policy(RoleName=name, PolicyName="inline", PolicyDocument=json.dumps({"Version": "2012-10-17", "Statement": [
        {"Effect": "Allow", "Resource": "*", "Action": [
            "logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents",
            "sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]}]}))
    url = lab.sqs.create_queue(QueueName=name, Attributes={"VisibilityTimeout": "30"})["QueueUrl"]
    arn = lab.sqs.get_queue_attributes(QueueUrl=url, AttributeNames=["QueueArn"])["Attributes"]["QueueArn"]
    uuid = None
    try:
        lab.lam.create_function(FunctionName=name, Runtime="python3.12", Handler="index.handler", Role=role,
                                Timeout=5, Code={"ZipFile": zipped.getvalue()})
        lab.lam.get_waiter("function_active_v2").wait(FunctionName=name)
        for start in (0, 10):
            lab.sqs.send_message_batch(QueueUrl=url, Entries=[{"Id": str(i), "MessageBody": "x"}
                                                              for i in range(start, start + 10)])
        uuid = lab.lam.create_event_source_mapping(FunctionName=name, EventSourceArn=arn, BatchSize=batch_size,
                                                   MaximumBatchingWindowInSeconds=1)["UUID"]
        group = f"/aws/lambda/{name}"
        events = lab.wait("20 messages handled",
                          lambda: (e := sleeper_events(group)) and sum(int(x[2]) for x in e) >= 20 and e, 90)
        spans = [(float(a), float(b)) for a, b, _ in events]
        print(f"batch size {batch_size}, each run sleeps 1 s: {len(events)} runs, sizes {[int(x[2]) for x in events]}, "
              f"at most {peak(spans)} at the same time, "
              f"{max(b for _, b in spans) - min(a for a, _ in spans):.1f} s from first start to last end")
    finally:
        if uuid:
            lab.lam.delete_event_source_mapping(UUID=uuid)
        lab.lam.delete_function(FunctionName=name)
        lab.sqs.delete_queue(QueueUrl=url)
        logs.delete_log_group(logGroupName=f"/aws/lambda/{name}")
        iam.delete_role_policy(RoleName=name, PolicyName="inline")
        iam.delete_role(RoleName=name)


run_id = lab.new_run_id()
for size in (1, 10):
    overlap(size, f"{size}-{run_id}")

print("\nOne payment sent 20 times in parallel through the API, MODE=naive, no barrier:")
lab.set_mode("naive")
try:
    for attempt in (1, 2, 3):
        payment_id = f"race-load-{attempt}-{run_id}"
        before = lab.points("c-1", "naive")
        with ThreadPoolExecutor(20) as pool:
            list(pool.map(lambda _: lab.deliver(payment_id, "o-1", 100000), range(20)))
        lab.wait("20 runs", lambda: len(lab.runs(payment_id)) >= 20, 90)
        lab.wait_queue_empty()
        rows = lab.runs(payment_id)
        invocations = {r["runId"]["S"].split("#")[0] for r in rows}
        print(f"  attempt {attempt}: {len(rows)} runs in {len(invocations)} invocations, "
              f"credited {(lab.points('c-1', 'naive') - before) // 10} time(s)")
finally:
    lab.set_mode("fixed")
