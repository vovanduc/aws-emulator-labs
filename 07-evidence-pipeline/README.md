# 07 · Evidence pipeline

A synthetic camera reports that a crane has stood idle in one zone. This lab turns those observations into one operational event, keeps the synthetic clip version locked, waits for a person to review the event, and only then computes an estimated cost. It runs on [AWS Emulator](https://docs.aws.amazon.com/emulator/latest/userguide/what-is-service.html), on your machine, with no AWS account.

Everything is synthetic: the camera is a script, the clip is three seconds of ffmpeg test video, there are no people or faces in the data, and the cost is a lab assumption (80,000 VND per worker-hour, whole VND, rounded down), not a real rate.

The pipeline has three properties, and each has a test:

1. **No duplicate events.** Kinesis delivers a record at least once, so the same observations can arrive again. The event id is a hash of site, zone, resource and start time, and the event is written with `attribute_not_exists`. Each event gets one workflow, named after the event id.
2. **Evidence that cannot be deleted during retention.** The clip version is written with S3 Object Lock in COMPLIANCE mode. Deleting that version before the retention ends returns `AccessDenied`.
3. **No cost before a human confirms.** The event stays `PENDING`, without any cost field, until someone answers the review request.

```mermaid
flowchart LR
  CAM["camera_sim.py<br/>synthetic camera"] -->|"PutRecord, key site/resource"| K[Kinesis detections]
  CAM -->|"clip, COMPLIANCE lock"| S3[("S3 evidence bucket<br/>Object Lock")]
  K -->|"event source mapping"| D["Lambda dwell-engine"]
  D <-->|"open span per resource"| ST[("DynamoDB dwell-state")]
  D -->|"TransactWriteItems:<br/>put event if new + reset span"| EV[("DynamoDB operational-events")]
  EV -->|"Streams, INSERT only"| R["Lambda review-starter"]
  R -->|"StartExecution name=event_id"| SF["Step Functions verify-event<br/>WaitForReview"]
  SF -->|"waitForTaskToken message"| Q[SQS review-queue]
  H["review.py<br/>approve or reject"] -->|"reads the message"| Q
  H -->|"SendTaskSuccess"| SF
  SF -->|"CONFIRMED"| C["Lambda settle-event<br/>cost"] --> EV
  SF -->|"REJECTED"| EV
```

```mermaid
stateDiagram-v2
  [*] --> PENDING: dwell-engine creates the event
  PENDING --> CONFIRMED: reviewer approves, cost is added
  PENDING --> REJECTED: reviewer rejects, no cost
  PENDING --> PENDING: any other answer fails the workflow
  CONFIRMED --> [*]
  REJECTED --> [*]
```

## How an event is made

`camera_sim.py` stamps one observation every 60 s of synthetic time. It does not wait: 61 records (an hour of `IDLE`, then `MOVING`) go out in well under a second. A record looks like this:

```json
{"camera_id":"CAM-07","site_id":"SITE-A","zone_id":"ZONE-3","resource_type":"CRANE","resource_id":"crane-01",
 "ts":"2026-12-21T13:24:00Z","track_id":"trk-0000","state":"IDLE","workers_nearby":2}
```

`dwell-engine` keeps one open span per resource in `dwell-state`. A span continues while the observations are `IDLE`, in the same zone, and no more than `MAX_GAP_SECONDS` (120) apart. A zone change or a longer silence starts a new span. When the resource becomes `MOVING` and the span lasted at least `DWELL_SECONDS` (600), the Lambda makes a `RESOURCE_WAIT` event: `started_at` is the first `IDLE`, `ended_at` the `MOVING` record, `affected_workers` the largest `workers_nearby` in the span. Shorter spans only reset the state.

The event and the span reset are one `TransactWriteItems` call. If the event already exists, the condition fails, the whole transaction is cancelled, and the Lambda treats that as the expected answer for a replay: it clears the span itself and goes on with the batch.

A new row in `operational-events` appears on the table's stream. `review-starter` starts an execution named after the `event_id`; `ExecutionAlreadyExists` is treated as "already started". The workflow sends `{event_id, taskToken}` to `review-queue` and waits. `review.py` reads the queue, puts back (visibility timeout 0) every message that belongs to another event, calls `SendTaskSuccess` for its own, and deletes the message only after that call worked. A `Choice` state goes to `settle-event` for `CONFIRMED`, to a DynamoDB update for `REJECTED`, and to a `Fail` state for anything else.

## Run it

You need Docker, the AWS CLI v2, `jq`, `zip`, `ffmpeg` and the repo's Python venv (see the repo root). From the repo root:

```bash
emulator/start.sh 9297                       # terminal 1: the emulator (stays in the foreground)

source emulator/env.sh 9297                  # terminal 2: point the CLI and SDKs at it
cd 07-evidence-pipeline
./deploy.sh                                  # 8 steps, about 15 s
../.venv/bin/python camera_sim.py idle-hour  # an hour of idle crane, then moving: one event
./show-events.sh                             # the event, PENDING, no cost
../.venv/bin/python review.py EVT-... approve   # use the event_id that show-events.sh printed
./show-events.sh                             # CONFIRMED, estimated_cost 240000 (3 workers x 80000)
./delete-evidence.sh EVT-...                 # AccessDenied while the clip is locked
../.venv/bin/pytest tests -q                 # about 70 s
./behavior-checks.sh                         # the emulator behavior listed below, command by command
./destroy.sh                                 # waits for the clip locks to end, then deletes everything
```

`camera_sim.py idle-short` sends five minutes of idle and then movement: below the 600 s threshold, so no event. `--retention SECONDS` sets how long the clip stays locked (default 60). `review.py EVENT_ID reject` marks the event `REJECTED` and adds no cost.

`destroy.sh` has to wait because the bucket cannot be emptied while a version is locked. It retries every 10 s for up to `DESTROY_WAIT_SECONDS` (default 300), then deletes every version and delete marker, then the bucket.

The emulator keeps state in memory only: stopping it removes everything, but a locked clip would stay in a real bucket until its retention ends.

## Emulator behavior this lab ran into

Run on emulator 1.0.1348. `./behavior-checks.sh` reproduces items 2 to 5. Docs links are the AWS pages that describe the behavior.

1. **No queue was needed to cut the call chain.** [Lab 03](../03-event-driven/) hit `States.Runtime ... a chain of in-process calls already 3 deep`. Here the whole path ran, Kinesis to Lambda to DynamoDB, the table stream to Lambda to Step Functions to SQS, then `SendTaskSuccess` to a Lambda and DynamoDB, and the emulator log has no such line. I did not find out which hop resets the count, so I make no claim about why.
2. **Before forced replay, I observed zero duplicate-event conflicts.** `behavior-checks.sh` counts 0 "already exists, skipped" log lines of `dwell-engine`. This counter does not detect every duplicate record delivery, so I forced both replay cases explicitly. AWS says [producer and consumer retries do produce duplicates](https://docs.aws.amazon.com/streams/latest/dev/kinesis-record-processor-duplicates.html), so don't count on the emulator to test your idempotency: the tests force both replays.
3. **Disabling and enabling a mapping does not replay; deleting it and creating a new one at `TRIM_HORIZON` does.** After disable and enable, 15 s later the duplicate count was still 0. After delete and create, the first replayed record was handled 4 s after the create call. The [Kinesis mapping page](https://docs.aws.amazon.com/lambda/latest/dg/services-kinesis-create.html) says polling after creation or update is eventually consistent and may take several minutes to start, so the emulator's 4 s says nothing about how long a real mapping takes. I found no AWS page that says what disable and enable does to the read position, so I do not compare that.
4. **`StartExecution` is idempotent for a running execution, as documented.** The same name and the same input returns the same execution ARN; the same name with other input, or after the execution stopped, returns `ExecutionAlreadyExists`. This matches the [StartExecution reference](https://docs.aws.amazon.com/step-functions/latest/apireference/API_StartExecution.html). It is why `review-starter` has to accept `ExecutionAlreadyExists`: by the time a stream record is redelivered, the first execution may already be closed.
5. **The COMPLIANCE retention and simple-delete behavior matched the cited documentation; the validation error codes are emulator observations, not verified AWS parity.** Per the [Object Lock page](https://docs.aws.amazon.com/AmazonS3/latest/userguide/object-lock.html): deleting a version under COMPLIANCE returns `AccessDenied` ("Access Denied because object protected by object lock."), shortening the retention returns `AccessDenied`, and a plain `DELETE` without a version id returns a delete marker while the locked version stays readable by version id. Also checked: lock headers on a bucket without Object Lock give `InvalidRequest`, a retain-until date in the past gives `InvalidArgument`, and suspending versioning on the bucket gives `InvalidBucketState` (the [docs](https://docs.aws.amazon.com/AmazonS3/latest/userguide/object-lock-managing.html) say versioning can't be suspended once Object Lock is on). After the retention ends the same delete works, which is what `destroy.sh` relies on. On real AWS, [COMPLIANCE mode cannot be undone before the date, even by the root user](https://docs.aws.amazon.com/AmazonS3/latest/userguide/object-lock.html); if you point this lab at a real account, keep the retention short.

Lambda `print` output reaches CloudWatch Logs on the emulator (`aws logs filter-log-events --log-group-name /aws/lambda/dwell-engine`); the tests read those log lines to know that a replay was processed.

## Shortcuts

- One shard, one producer sending records one by one. The engine assumes the records of one resource arrive in time order. If old records are replayed while a newer span is open, that span restarts.
- A record that cannot be parsed is logged and skipped. There is no dead-letter queue.
- The camera sends one clip per event. The engine stores its reference in `evidence_ids` and does not check that the clip exists or is locked.
- `WaitForReview` has no `TimeoutSeconds` and no `HeartbeatSeconds`: there is no application-defined review timeout, and on AWS an unanswered callback remains bounded by the execution's one-year maximum duration ([source](https://docs.aws.amazon.com/step-functions/latest/dg/connect-to-resource.html#wait-token-hearbeat)). The ASL has no `Retry` blocks.
- Cost is a lab assumption: `duration_seconds / 3600 x affected_workers x HOURLY_RATE_VND`, whole VND, rounded down.
- The lab says nothing about whether a clip is authentic. It only keeps one version of one synthetic file from being deleted for a set time.

## Files

| File | What it is |
|------|------------|
| `deploy.sh`, `destroy.sh` | create / delete everything with the AWS CLI; `destroy.sh` waits for the clip locks |
| `src/` | the three Lambda functions (Python 3.12): `dwell_engine.py`, `review_starter.py`, `settle_event.py` |
| `statemachine.asl.json` | the review workflow, with `__REGION__`, `__ACCOUNT__` and `__QUEUE_URL__` filled in by `deploy.sh` |
| `camera_sim.py` | synthetic camera: scenarios `idle-hour` and `idle-short`, uploads the locked clip |
| `review.py` | answers a pending review: `EVENT_ID approve` or `reject` |
| `show-events.sh`, `delete-evidence.sh` | print the events; try to delete an event's clip version |
| `tests/test_pipeline.py` | pytest: one event for an idle hour, none for a short idle, locked evidence, approve, reject, an unknown answer, two kinds of replay, a repeated stream record |
| `behavior-checks.sh` | reproduces the emulator behavior above |
