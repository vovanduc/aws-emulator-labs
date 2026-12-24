# 08 · Payment webhook: duplicates, batches and a race

A pretend payment gateway posts a signed webhook. One Lambda checks the signature and queues it, another marks the order `PAID` and credits loyalty points (1 point per 10,000 VND). The worker has two modes, `naive` and `fixed`, so you can measure both on the same emulator. Everything runs on [AWS Emulator](https://docs.aws.amazon.com/emulator/latest/userguide/what-is-service.html), on your machine, with no AWS account.

```mermaid
flowchart LR
  G["gateway.py"] -->|"POST + x-signature"| API[HTTP API]
  API --> R[Lambda wh-receiver]
  R -->|"202 after SendMessage"| Q[SQS wh-payments]
  Q -->|"batch of 10"| W[Lambda wh-worker]
  Q -->|"after 3 receives"| D[SQS wh-payments-dlq]
  W --> O[(DynamoDB wh-orders)]
  W --> P[(DynamoDB wh-points)]
  W --> N[(DynamoDB wh-runs: one row per run)]
```

The race, in `naive` mode:

```mermaid
sequenceDiagram
  participant A as run A
  participant T as wh-points
  participant B as run B
  A->>T: get SEEN#35;pay
  T-->>A: nothing
  B->>T: get SEEN#35;pay
  T-->>B: nothing
  Note over A,B: both passed the check
  A->>T: ADD 10 points, put SEEN#35;pay
  B->>T: ADD 10 points, put SEEN#35;pay
```

## Results

From `./scenarios.sh` on emulator 1.0.1344:

| | expected | naive | fixed |
|---|---:|---:|---:|
| points after 3 sends of one payment | 12 | 12 | 12 |
| batch: points credited (9 good payments) | 9 | 3 | 9 |
| batch: messages in the DLQ (1 bad message) | 1 | 10 | 1 |
| batch: message runs in total | 12 | 12 | 12 |
| race: points for one payment | 10 | 20 | 10 |

In the naive batch the three payments ahead of the bad one ran 3 times each and were credited once. The six behind it never ran. All ten ended up in the DLQ. Run counts are what this emulator did: a standard queue [can deliver more than once and out of order](https://docs.aws.amazon.com/AWSSimpleQueueService/latest/SQSDeveloperGuide/standard-queues.html), so the tests assert outcomes, not exact run counts (the direct-invoke test fixes the order inside the event).

The fix has two parts:

- [`ReportBatchItemFailures`](https://docs.aws.amazon.com/lambda/latest/dg/services-sqs-errorhandling.html): the handler catches errors per record and returns the SQS `messageId` of the failed ones. An exception that escapes the handler still fails the whole batch.
- A ledger: each credit is one item `PAY#<paymentId>`, written with `attribute_not_exists`. The balance is the sum of the items.

## Run it

You need Docker, the AWS CLI v2, `jq`, `zip`, `openssl` and the repo's Python venv (see the repo root). From the repo root:

```bash
emulator/start.sh 9297                 # terminal 1: the emulator (stays in the foreground)

source emulator/env.sh 9297            # terminal 2
cd 08-payment-webhook
./deploy.sh                            # about 20 s
../.venv/bin/pytest tests -q           # 20 tests, about 4 minutes (redeliveries wait 19 s each)
./scenarios.sh                         # the table above, about 3 minutes (or one part: ./scenarios.sh race)
./behavior-checks.sh
../.venv/bin/python gateway.py pay-1 o-1 250000 --repeat 3   # poke it by hand
./destroy.sh
```

## Test hooks

`RACE_BARRIER=2` makes a run wait, after its check and before the credit, until a second run of the same payment has arrived (2 s deadline, under the 3 s function timeout). Without it the race depends on timing. `CRASH_AFTER_PAID=<paymentId>` raises once between the order update and the credit. Both are empty after `deploy.sh`.

## Limits

- Marking the order `PAID` and crediting points are two writes, not one. A crash between them is repaired by the redelivery (tested). If both must happen or neither, use `TransactWriteItems` as in lab 07.
- The ledger does not notice the same `paymentId` arriving with a different amount or order.
- `maxReceiveCount` is 3 to keep the demo short. The [Lambda docs](https://docs.aws.amazon.com/lambda/latest/dg/services-sqs-configure.html) recommend at least 5.
- The HMAC check is application code. The emulator is for development only, do not use it to test security.

## Emulator behavior this lab ran into

`./behavior-checks.sh` reproduces these.

- A mapping whose function timeout (3 s) exceeds the queue's visibility timeout (2 s) is refused with `InvalidParameterValueException`, [as documented](https://docs.aws.amazon.com/lambda/latest/dg/services-sqs-configure.html).
- `update-event-source-mapping` can add and remove `ReportBatchItemFailures`, and the change takes effect. No need to recreate the mapping.
- With batch size 1 and 20 waiting messages, up to 18 runs overlapped. The [AWS scaling page](https://docs.aws.amazon.com/lambda/latest/dg/services-sqs-scaling.html) says Lambda starts with 5 concurrent batches and adds up to 300 per minute, so don't read this number as AWS's.
- 20 parallel sends of one payment, without the barrier, were gathered into 2 or 3 invocations and credited once in 3 attempts. Don't expect the race to show up on its own here.
- `start-message-move-task` moved a message from a DLQ back to its source queue.

## Files

| File | What it is |
|------|------------|
| `deploy.sh`, `destroy.sh` | create / delete everything with the AWS CLI |
| `src/receiver.py`, `src/worker.py` | the two Lambda functions (Python 3.12) |
| `gateway.py` | signs and sends a webhook |
| `lab.py` | mode switching and the scenarios, shared by tests and `scenarios.py` |
| `tests/` | pytest |
| `scenarios.sh`, `scenarios.py` | the three scenarios in both modes |
| `behavior-checks.sh`, `observe.py` | the observations above |
