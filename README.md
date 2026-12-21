# aws-emulator-labs

Hands-on labs for [AWS Emulator](https://docs.aws.amazon.com/emulator/latest/userguide/what-is-service.html), the local emulator of the AWS APIs that AWS released in November 2026. Everything here runs on your machine with no AWS account. I wrote and ran these labs on a Mac (Apple silicon) with emulator v1.0.1344.

| Folder | What you build |
|---|---|
| [`01-getting-started/`](01-getting-started/) | Install the emulator, point the AWS CLI and SDKs at it, run a smoke test |
| [`02-serverless-api/`](02-serverless-api/) | Orders REST API: API Gateway HTTP API, Lambda (Python 3.12), DynamoDB |
| [`03-event-driven/`](03-event-driven/) | The same orders flow driven by events: EventBridge, SQS, Step Functions, SNS fan-out, plus IAM mistakes made on purpose and fixed |
| [`04-semantic-search/`](04-semantic-search/) | Semantic product search: a local embedding model, vectors and filtered queries in S3 Vectors, behind an HTTP API and Lambda; shows what Bedrock Runtime does not run |

## Start the emulator
You need Docker, Bash, the AWS CLI v2 and curl. AWS doesn't publish a prebuilt image, so the first run builds one from [`emulator/Dockerfile`](emulator/Dockerfile) (the Dockerfile from the AWS docs).

```bash
# terminal 1: runs in the foreground, Ctrl+C stops it and drops all state
emulator/start.sh 9297

# terminal 2: point the AWS CLI and SDKs at it, then check
source emulator/env.sh 9297
aws sts get-caller-identity   # Account must be 000000000000
```

`start.sh` publishes the API port and the next 20 ports (for API Gateway and other resource endpoints) on `127.0.0.1` only. Run two emulators at once by giving them ports more than 20 apart.

For the Python tests: `python3 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt`.

## Limits to keep in mind
The emulator keeps state in memory, serves one account (`000000000000`) and one Region per process, and Bedrock returns a stub answer instead of running a model. AWS says not to use it to test security. Each lab README notes the emulator behavior that lab ran into.

## License
MIT. See [LICENSE](LICENSE).
