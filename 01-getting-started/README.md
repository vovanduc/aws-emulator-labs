# 01 – Getting started with AWS Emulator

Scripts for article 1, "AWS Emulator from A to Z". Start an emulator first (`emulator/start.sh 9297`), then run from the repo root:

| Script | What it does |
|---|---|
| `smoke.sh [PORT]` | STS, S3, presigned URL fetched with `curl`, DynamoDB. Deletes only what it created. |
| `troubleshoot.sh [PORT]` | Reproduces the errors in the "Troubleshooting" section (dotted Lambda name, calls before a resource is ready, wrong credentials, port in use, `localhost`). |
| `lifecycle.sh PORT` | Starts a throwaway emulator, creates a bucket, stops it, starts it again and shows the state is gone. Use a port no other emulator uses. |
| `lambda-probe.sh [PORT] [CONTAINER]` | Prints the Python version and `platform.machine()` that a Lambda function reports. |
| `node/run.sh [PORT]` | Node.js SDK v3 check, with and without `NODE_EXTRA_CA_CERTS`, and with `localhost` as the endpoint. Run `npm install` in `node/` first. |

All scripts source `emulator/env.sh`, so they fail unless the emulator on PORT reports account `000000000000`.
