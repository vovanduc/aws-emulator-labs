# 05 · Drone geofence

A synthetic drone flies a generated path over Ho Chi Minh City, straight through a rectangle I drew and named `DEMO-ZONE`. Two kinds of alert come out of it: one when the altitude goes above 120 m, one when the drone enters or leaves the zone. Everything runs on [AWS Emulator](https://docs.aws.amazon.com/emulator/latest/userguide/what-is-service.html), on your machine, with no AWS account.

**All data here is made up.** `DEMO-ZONE` is a demo zone, not an airport and not an official no-fly area. 120 m is a threshold this lab picked. Nothing here says what is allowed or forbidden anywhere.

![The synthetic flight: the path, DEMO-ZONE, the points inside it and the points above 120 m](../docs/diagrams/05-flight-map.png)

```mermaid
flowchart LR
  F["fly.py<br/>123 points, one per 2 s"] -->|"publish drones/ID/telemetry"| T[AWS IoT Core]
  T -->|"rule altitude_alert<br/>WHERE alt_m > 120"| N[SNS drone-alerts]
  T -->|"rule track_position"| Q[SQS position-feed]
  Q --> R["relay.py<br/>(on your machine)"]
  R -->|BatchUpdateDevicePosition| K["Location tracker<br/>drone-fleet"]
  K -->|linked| G["Geofence collection<br/>no-fly-zones: DEMO-ZONE"]
  G -->|"ENTER / EXIT"| E[EventBridge]
  E -->|"rule geofence-events"| L[Lambda geofence-alert]
  L --> D[(DynamoDB flight-incidents)]
  L --> N
  N -->|"raw delivery"| O[SQS ops-inbox]
```

Every message in `ops-inbox` has an `alertType`: `ALTITUDE` (from the IoT rule's SQL) or `GEOFENCE` (from the Lambda).

## Run it

You need Docker, the AWS CLI v2, `jq`, `zip` and the repo's Python venv (see the repo root). From the repo root:

```bash
emulator/start.sh 9297                 # terminal 1: the emulator (stays in the foreground)

source emulator/env.sh 9297            # terminal 2: point the CLI and SDKs at it
cd 05-drone-geofence
./deploy.sh                            # 8 steps, 10 to 14 s
./demo.sh                              # fly one drone, print incidents and alerts
../.venv/bin/pytest tests -q
./emulator-limits.sh                   # the two emulator limits described below
../.venv/bin/python filtering-check.py # what TimeBased position filtering stores
../.venv/bin/python plot_flight.py     # redraw ../docs/diagrams/05-flight-map.png
./destroy.sh
./leftovers.sh                         # every line must say 0
```

The emulator keeps state in memory only: stopping it removes everything.

## What the pieces do

| Piece | What it does |
|---|---|
| `flight.py` | The fixture. 123 points, `ts` 2 s apart, speed 12 m/s, from west of the zone to east of it. 29 points are inside `DEMO-ZONE`, 12 have `alt_m` above 120 (8 before the zone, 4 inside). |
| `fly.py DRONE_ID` | Publishes every point to `drones/DRONE_ID/telemetry` with `iot-data publish`. It sends them as fast as the emulator takes them (under a second), but `ts` still advances 2 s per point and ends at the current time. |
| IoT rule `altitude_alert` | `SELECT *, topic(2) AS droneId, 'ALTITUDE' AS alertType FROM 'drones/+/telemetry' WHERE alt_m > 120`, action SNS `drone-alerts`. |
| IoT rule `track_position` | `SELECT *, topic(2) AS droneId FROM 'drones/+/telemetry'`, action SQS `position-feed`. See the next section for why it is not the `location` action. |
| `relay.py` | Reads `position-feed`, sorts the points by `ts`, and calls `BatchUpdateDevicePosition` once per point on tracker `drone-fleet`. |
| Tracker `drone-fleet` | Created with the default `PositionFiltering` (`TimeBased`), linked to geofence collection `no-fly-zones`. |
| Lambda `geofence-alert` | Triggered by the EventBridge rule `geofence-events` (`source: aws.geo`, `detail-type: Location Geofence Event`). Writes one item to `flight-incidents` and one message to `drone-alerts`. |
| `flight-incidents` | Key `droneId` + `eventId` (the id of the EventBridge event, so a redelivery overwrites the same item). `SampleTime`, `GeofenceId`, `EventType` are attributes. |
| SNS `drone-alerts` → SQS `ops-inbox` | Raw message delivery, so the queue body is the JSON the rule or the Lambda published. |

## Emulator behavior this lab ran into

`./emulator-limits.sh` reproduces the first two items; `python filtering-check.py` the third. I tested on emulator 1.0.1348. I did not run any of this against real AWS: where I say "AWS does X", the source is the linked docs page.

**1. The IoT rule action `location` is accepted and then does nothing.** [The docs](https://docs.aws.amazon.com/iot/latest/developerguide/location-rule-action.html) describe an action that sends `deviceId`, `latitude`, `longitude` and `timestamp` to a tracker, which is the obvious way to do this lab. On the emulator, `create-topic-rule` accepts it, and the SQS action on the same rule delivers its message, but `get-device-position-history` stays empty, both with substitution templates and with fixed values. I found nothing in the emulator log about it.

**2. The `boto3` inside the emulator's Lambda has no Amazon Location client.** Creating the client works; the first call fails with `UnknownServiceError: Unknown service: 'location'` followed by the list of service names the emulator's Lambda does know. The [Lambda docs](https://docs.aws.amazon.com/lambda/latest/dg/lambda-python.html) say the Python runtime "includes the SDK for Python (Boto3)", and the `boto3` on my machine (1.45.5) has `location`, so a Lambda that updates the tracker is the standard answer on AWS and not an option here.

Because of both, the position path is: IoT rule → SQS → `relay.py` on your machine → tracker. On AWS you would delete the queue and `relay.py` and put the one `location` action in `track_position`, with a role that allows `geo:BatchUpdateDevicePosition` on the `drone-fleet` tracker ARN instead of `sqs:SendMessage` ([docs](https://docs.aws.amazon.com/iot/latest/developerguide/location-rule-action.html)); I did not try that on real AWS. `relay.py` sorts by `ts` because the [SQS rule action docs](https://docs.aws.amazon.com/iot/latest/developerguide/sqs-rule-action.html) say there is no ordering guarantee and no FIFO support, and a geofence compares each position with the previous one.

**3. Chain depth did not bite here.** In [lab 03](../03-event-driven/) the emulator stopped a chain of 3 nested in-process calls. In this lab the longest chain is tracker update → geofence → EventBridge → Lambda → DynamoDB and SNS → SQS, and it ran end to end with no queue between EventBridge and the Lambda. The one queue I did have to add, `position-feed`, is there for the reason in item 1 and 2, not for depth.

**4. `TimeBased` position filtering, compared with the docs.** [The trackers page](https://docs.aws.amazon.com/location/latest/developerguide/trackers.html) says every update is evaluated against the linked geofences and only one update per 30 seconds is stored per device. On the emulator, `filtering-check.py` flew 123 points, 2 s apart, and the history held 9 of them, each 30 s after the previous one. ENTER and EXIT carried the `SampleTime` of the first point inside the zone and of the first point after it, and neither of those two samples is in the history. So the geofence did see points the tracker did not keep, as the docs describe. I only tested `TimeBased`; `DistanceBased` and `AccuracyBased` are untried.

## Shortcuts

- One drone per test run; `ops-inbox` is shared, so a test drains it and keeps only its own drone's messages.
- The Lambda does a plain `PutItem` and a plain `Publish`. A redelivered EventBridge event rewrites the same item but publishes the alert again.
- No dead-letter queue, no application-level retry logic or explicitly configured retry policies, no alarms.
- `relay.py` reads until the queue is empty and then sends everything sorted. It is a script, not a service.
- The fixture's path is a straight line.

## Files

| File | What it is |
|------|------------|
| `deploy.sh`, `destroy.sh`, `leftovers.sh` | create / delete everything with the AWS CLI; print what is left |
| `src/geofence_alert.py` | the Lambda |
| `flight.py`, `fly.py`, `relay.py` | the fixture, the publisher, the stand-in for the `location` action |
| `plot_flight.py` | draws `../docs/diagrams/05-flight-map.png` from the fixture |
| `tests/test_flight.py` | pytest: one ENTER then EXIT, altitude alerts = points above 120 m, geofence alerts in the inbox, filtering behavior |
| `demo.sh` | flies one drone and prints incidents and alerts |
| `emulator-limits.sh`, `filtering-check.py` | reproduce items 1, 2 and 4 above |
