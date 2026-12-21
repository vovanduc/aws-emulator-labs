# 06 · Robot fleet OTA

Five simulated walking robots get a new walking policy over the air. An operator sends the new version to the whole fleet; each robot checks the file against a SHA-256 hash, tries to "boot" it, and reports back. If too many robots fail, the job stops, and the robots that failed still run the old policy. It runs on [AWS Emulator](https://docs.aws.amazon.com/emulator/latest/userguide/what-is-service.html), with no AWS account.

The robots are inspired by small open-source biped robots that run an ONNX walking policy and keep the old release when a new one fails to boot. They are plain Python scripts here. The `.onnx` files in S3 are a few fake bytes (`FAKE-ONNX walk-v2`), not models.

```mermaid
flowchart LR
  OP[rollout.py<br/>operator] -->|desired = walk-v3| SH[(Device Shadow<br/>per robot)]
  OP -->|SHA-256, presigned URL| JOB[IoT Job<br/>rollout + abort config]
  S3[(S3 robot-policies<br/>walk-v1 / v2 / v3)] -. signed URL .-> OP
  JOB -->|start-next-pending-job-execution| R[robot.py<br/>duck-01 ... duck-05]
  R -->|download, check SHA-256, boot test| S3
  R -->|SUCCEEDED / FAILED + reason| JOB
  R -->|reported = new policy, only on success| SH
  SH -->|delta = desired minus reported| T[fleet_table.py]
  JOB --> T
```

## What happens in a rollout

The operator writes the wanted policy into every robot's shadow (`desired`) and creates a job whose document holds the version, a presigned S3 URL and the file's SHA-256. The job has two settings that matter:

- `jobExecutionsRolloutConfig`: `maximumPerMinute: 2`. This is how fast robots are *told* about the job. It is not a limit on how many run at once.
- `abortConfig`: cancel when `FAILED` reaches 35% of the executions, after at least 4 robots have executed.

A robot calls `start-next-pending-job-execution`, downloads the file, compares the hash, and runs a boot check. On success it writes `reported.policy` and reports `SUCCEEDED`. On any failure it reports `FAILED` with a reason and does not touch `reported`.

| Scenario | What the lab does | End state |
|---|---|---|
| A. `walk-v2`, nothing fails | 5 robots succeed | job `COMPLETED`, all 5 `reported = walk-v2`, `delta` empty |
| B. `walk-v3`, fixed schedule | `duck-01`, `duck-02` succeed; `duck-03`, `duck-04` fail; `duck-05` has not started | job `CANCELED`; `duck-05`'s execution `CANCELED`; failed robots still `walk-v2`; `desired = walk-v3` everywhere, so `delta` on `duck-03`..`05` shows `walk-v3` |
| B2. same, but `duck-05` is already `IN_PROGRESS` | | job `CANCELED`; `duck-05` stays `IN_PROGRESS` |
| Restore | `rollout.py --restore walk-v2` | `desired = walk-v2` everywhere; a second job rolls back `duck-01` and `duck-02`, which took `walk-v3`; `delta` empty after they run it |
| Wrong hash | job document carries a hash that does not match the file | robot reports `FAILED`, `reported` unchanged |
| Expired URL | presigned URL valid for 1 s | robot reports `FAILED: download failed: HTTP 403` |

The abort only cancels executions that are still `QUEUED`. It is not a rollback: `duck-01` and `duck-02` keep `walk-v3`, and an `IN_PROGRESS` execution carries on (the [job configuration page](https://docs.aws.amazon.com/iot/latest/developerguide/jobs-configurations-details.html) says the same). Keeping the old policy on the failed robots is `robot.py`'s doing, not the job's. The numbers are chosen so only the second failure aborts: the first is 1 of 3 finished executions (33%), the second is 2 of 4 (50%). The AWS docs describe `minNumberOfExecutedThings` two ways: the [API reference](https://docs.aws.amazon.com/iot/latest/apireference/API_AbortCriteria.html) says "receive job execution notifications", while the [job configuration guide](https://docs.aws.amazon.com/iot/latest/developerguide/job-configurations-api.html) says "completed job executions" and computes the percentage over completed executions. This lab can't tell the readings apart: with 35% the first failure stays below the threshold and the second goes over it either way. I did not check what AWS does.

## Run it

You need Docker, the AWS CLI v2, `jq` and the repo's Python venv (see the repo root). From the repo root:

```bash
emulator/start.sh 9297                 # terminal 1: the emulator (stays in the foreground)

source emulator/env.sh 9297            # terminal 2: point the CLI and SDKs at it
cd 06-robot-fleet-ota
./deploy.sh                            # 3 steps, a few seconds
../.venv/bin/python fleet_table.py     # the fleet before any rollout

../.venv/bin/python rollout.py walk-v2
for n in 1 2 3 4 5; do ../.venv/bin/python robot.py duck-0$n; done
../.venv/bin/python fleet_table.py     # job COMPLETED, everyone on walk-v2

../.venv/bin/python rollout.py walk-v3
../.venv/bin/python robot.py duck-01
../.venv/bin/python robot.py duck-02
../.venv/bin/python robot.py duck-03 --fail
../.venv/bin/python robot.py duck-04 --fail
../.venv/bin/python fleet_table.py     # job CANCELED, duck-05 CANCELED, delta on duck-03..05

../.venv/bin/python rollout.py --restore walk-v2
../.venv/bin/python robot.py duck-01
../.venv/bin/python robot.py duck-02
../.venv/bin/python fleet_table.py     # delta empty again

../.venv/bin/pytest -q
./emulator-gaps.sh                     # the three emulator differences below
./destroy.sh
```

`rollout.py walk-v2 --sha256 <64 hex digits>` lies about the hash, and `--url-expires 1` makes the signed URL expire after one second. Both leave a job behind with 4 robots `QUEUED`; cancel it with `aws iot cancel-job --job-id ...` before running another scenario, because a robot takes the next pending job, and that may be the old one. The emulator keeps state in memory only: stopping it removes everything.

## Emulator behavior this lab ran into

All four were observed on emulator 1.0.1348. None of them is checked against real AWS; the claims are about what the AWS docs say.

1. **The presigned-URL placeholder is not replaced.** The [docs](https://docs.aws.amazon.com/iot/latest/developerguide/create-manage-jobs.html) say a job document can hold `${aws:iot:s3-presigned-url-v2:https://s3.region.amazonaws.com/bucket/key}` and that AWS IoT swaps in a presigned URL when a device requests the document. On the emulator the robot receives the placeholder text unchanged, from `start-next-pending-job-execution`. The lab works around it: `rollout.py` signs the URL itself, so the URL has to stay valid for the whole rollout (one hour by default).
2. **Rollout and presigned-URL settings are accepted and not kept.** `create-job` with `maximumPerMinute=1` creates all 5 executions in the same second, and `describe-job` returns `{}` for `jobExecutionsRolloutConfig`; it returns `{}` for `presignedUrlConfig` too. The docs describe the rate as the maximum number of things notified per minute ([API reference](https://docs.aws.amazon.com/iot/latest/apireference/API_JobExecutionsRolloutConfig.html)).
3. **Rules do not see shadow topics.** The shadow gets its `delta`, but a rule on `$aws/things/+/shadow/update/delta` (and one on `update/accepted`) receives nothing, while a rule on a plain topic works. The [shadow MQTT page](https://docs.aws.amazon.com/iot/latest/developerguide/device-shadow-mqtt.html) says AWS IoT publishes the delta to that topic, and the [FROM clause page](https://docs.aws.amazon.com/iot/latest/developerguide/iot-sql-from.html) says a rule fires for every message on a matching topic. The lab therefore reads shadows directly.
4. **A job canceled by `abortConfig` has no `reasonCode` and no `comment`.** The [CLI jobs page](https://docs.aws.amazon.com/iot/latest/developerguide/manage-job-cli.html) says the service fills both in on an abort. After scenario B, `aws iot describe-job --job-id <job> | jq '.job | {status, reasonCode, comment}'` gives `CANCELED`, `null`, `null`.

## Shortcuts

- Robots talk to the HTTP data plane (`iot-data`, `iot-jobs-data`), not MQTT, and one script call handles one job.
- The "boot test" is a flag (`--fail`) plus a check that the file starts with `FAKE-ONNX`.
- There is no code signing of the artifact, only the SHA-256 in the job document.
- No IoT policies per robot. AWS says not to use the emulator to test security, so nothing here says anything about device security.
- The shadow is the classic unnamed shadow with `policy` and `battery_pct`.

## Files

| File | What it is |
|------|------------|
| `deploy.sh`, `destroy.sh` | create / delete the bucket, the group, the 5 things and their shadows (`destroy.sh` also removes the jobs) |
| `fleet.py` | names, clients, shadow helpers, `reset()` for the tests |
| `rollout.py` | operator: `VERSION` for a rollout, `--restore VERSION` to put the fleet back |
| `robot.py` | one robot: take the next job, check the hash, boot test, report |
| `fleet_table.py` | the table: reported, desired, delta and job execution per robot |
| `emulator-gaps.sh` | reproduces differences 1 to 3 and cleans up after itself |
| `tests/test_fleet.py` | pytest: scenarios A, B, B2, restore, wrong hash, expired URL |
