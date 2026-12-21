# 03 · Event-driven Orders

A `POST /orders` saves an order as `PENDING`, then a workflow decides `CONFIRMED` or `REJECTED` and tells two other systems. Everything runs on [AWS Emulator](https://docs.aws.amazon.com/emulator/latest/userguide/what-is-service.html), on your machine, with no AWS account.

```mermaid
flowchart LR
  C[client] -->|POST /orders| G[HTTP API]
  G --> L[Lambda orders-api]
  L -->|status PENDING| D[(DynamoDB orders)]
  L -->|PutEvents OrderPlaced| B[EventBridge bus orders]
  B -->|rule order-placed| I[SQS order-intake]
  I -->|EventBridge Pipe| S[Step Functions order-workflow]
  S --> R[Lambda reserve-stock] --> P[Lambda charge-payment] --> Q{total 1000 or less?}
  Q -->|yes| OK[DynamoDB: CONFIRMED]
  Q -->|no| NO[DynamoDB: REJECTED]
  OK --> N[SNS order-events]
  NO --> N
  N --> E[SQS order-email]
  N --> A[SQS order-analytics]
```

The server computes `total` from `items` (the client's `total` is ignored) and keeps money as `Decimal`. `charge-payment` declines a total above 1000. If a Lambda step fails, the workflow rejects the order instead of leaving it `PENDING`.

## Run it

You need Docker, the AWS CLI v2, `jq`, `zip` and the repo's Python venv (see the repo root). From the repo root:

```bash
emulator/start.sh 9297                 # terminal 1: the emulator (stays in the foreground)

source emulator/env.sh 9297            # terminal 2: point the CLI and SDKs at it
cd 03-event-driven
./deploy.sh                            # 8 steps, about 25 s
./demo.sh                              # one confirmed and one rejected order, step by step
../.venv/bin/pytest tests -q
./break-and-fix.sh                     # three permission mistakes, broken then fixed
./destroy.sh
```

The emulator keeps state in memory only: stopping it removes everything.

## Why there is an SQS queue between the rule and the state machine

My first design sent the EventBridge rule straight to the state machine. On this emulator (v1.0.1344) every task in that state machine then failed, as soon as the request came in through the HTTP API:

```text
States.Runtime: the 'Invoke' call of Lambda would be made from a chain of in-process calls
already 3 deep, which is as deep as this emulator carries one, so nothing was run for it
```

`./chain-depth-limit.sh` reproduces it: the chain HTTP API → Lambda → PutEvents → state machine → Lambda fails, and the same chain started by invoking `orders-api` directly (one call less) works. The limit is not in the user guide and I found no setting for it. A DynamoDB task fails the same way, so it is not about Lambda. I did not test what real AWS does here, so this README makes no claim about it.

The fix that works on the emulator: the rule writes to the queue `order-intake`, and an [EventBridge Pipe](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-pipes.html) reads the queue and starts the state machine, which, on this emulator, starts a new chain, and the workflow then runs. The Pipe hands the state machine a batch (an array), so the first state, `ExtractOrder`, takes element 0.

## Three permission mistakes (`break-and-fix.sh`)

None of the three fails at the call that creates the mistake. Cases 1 and 3 stay silent: the publish and the PutEvents call succeed, and the message never arrives. Case 2 shows up later, as a failed execution.

| # | Mistake | What you see | Fix |
|---|---------|--------------|-----|
| 1 | SQS queue has no policy that lets `sns.amazonaws.com` send to it | `subscribe` and `publish` succeed, no message ever arrives | queue policy for `sns.amazonaws.com` with `aws:SourceArn` = the topic |
| 2 | State machine role does not trust `states.amazonaws.com` | creating the state machine works; the execution fails: `The principal states.amazonaws.com is not authorized to assume the provided role.` | add `states.amazonaws.com` to the role's trust policy |
| 3 | SQS queue has no policy for `events.amazonaws.com` | `PutEvents` returns `FailedEntryCount: 0`, no message arrives, the rule's `FailedInvocations` metric goes up | queue policy for `events.amazonaws.com` with `aws:SourceArn` = the rule |

In 1 and 3 the message sent before the fix is lost. The script also prints the emulator's own log line for each case (only when the emulator runs in Docker).

## Duplicates

A standard SQS queue [delivers every message at least once, and a message can arrive more than once](https://docs.aws.amazon.com/AWSSimpleQueueService/latest/SQSDeveloperGuide/standard-queues.html). The Pipe reads from one, so the workflow could start twice for the same order. The `Confirm` and `Reject` steps are conditional updates (`status = PENDING`): a second run fails the condition, a `Catch` sends it to `AlreadyProcessed`, and the order does not change. `./demo.sh` ends by starting the workflow a second time to show this.

## Shortcuts

- `orders-api` saves the order, then calls `PutEvents`. If the second call fails, the order stays `PENDING` (no outbox).
- `GET /orders` reads one `Scan` page.
- `reserve-stock` does not touch any stock; it only marks the step.
- The ASL has no `Retry` blocks. Real systems usually want them on Lambda tasks.

## Files

| File | What it is |
|------|------------|
| `deploy.sh`, `destroy.sh` | create / delete everything with the AWS CLI |
| `src/` | the three Lambda functions (Python 3.12) |
| `statemachine.asl.json` | the workflow, with `__REGION__` / `__ACCOUNT__` filled in by `deploy.sh` |
| `tests/test_flow.py` | pytest: confirm, reject, server-side total, one message per queue and order, 400 |
| `demo.sh` | prints every step for two orders and a duplicate run |
| `break-and-fix.sh` | the three permission mistakes |
| `chain-depth-limit.sh` | reproduces the emulator limit above |
