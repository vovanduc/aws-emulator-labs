# Lab 2: Orders REST API on AWS Emulator

A small serverless API: API Gateway **HTTP API** → one Lambda (`orders-api`, Python 3.12) → DynamoDB table `orders`.

| Route | Result |
|---|---|
| `POST /orders` | 201 + the new order (`status=PENDING`). 400 with `message` if the body is bad. |
| `GET /orders` | 200 + list of orders |
| `GET /orders/{orderId}` | 200 + order, or 404 |

An order is `{customer, items: [{sku, qty, price}]}`. The Lambda computes `total` from the items (`qty * price`, stored as a DynamoDB Number, never a float). `qty` must be an integer above 0, `price` a number of 0 or more.

`GET /orders` is a DynamoDB `Scan`. That is fine for a lab. In production use a Query on an index and paginate.

## Prerequisites
Docker, AWS CLI v2, `zip`, and the repo's `.venv` (see the root `requirements-dev.txt`).

## Run it
```bash
# terminal 1: start the emulator (state lives in memory; Ctrl+C drops it all)
emulator/start.sh 9400

# terminal 2, from the repo root
source emulator/env.sh 9400
02-serverless-api/deploy.sh                 # prints the API URL, saves it in .api-url
```

Try it. `curl` ignores `AWS_CA_BUNDLE`, so pass the emulator CA yourself:
```bash
API=$(cat 02-serverless-api/.api-url)
curl --cacert "$AWS_CA_BUNDLE" -X POST "$API/orders" -H 'content-type: application/json' \
  -d '{"customer":"an","items":[{"sku":"A1","qty":2,"price":9.5}]}'
curl --cacert "$AWS_CA_BUNDLE" "$API/orders"
curl --cacert "$AWS_CA_BUNDLE" "$API/orders/does-not-exist"      # 404
curl --cacert "$AWS_CA_BUNDLE" -X POST "$API/orders" -d '{"customer":"an"}'   # 400
```

Test (calls the real endpoint over HTTPS, reads the URL from `.api-url`):
```bash
.venv/bin/pytest 02-serverless-api/tests -q
```

Clean up:
```bash
02-serverless-api/destroy.sh
```

## Two things to try
- **Forget the permission.** `SKIP_PERMISSION=1 02-serverless-api/deploy.sh`, then `curl` any route: API Gateway answers `500 {"message":"Internal Server Error"}` because the function has no resource policy for `apigateway.amazonaws.com`. Fix it with `aws lambda add-permission` (the last step of `deploy.sh`).
- **Look at the Lambda runtime.** `02-serverless-api/probe/run.sh` (after `deploy.sh`) deploys a throwaway function and prints the Python version, `boto3` version, `AWS_LAMBDA_*` variables and cold vs warm invoke times.

## Notes
- Use `127.0.0.1`, not `localhost`. The API URL gets its own port inside the emulator's port range (`PORT+1` to `PORT+20`).
- `deploy.sh` is meant for a fresh emulator. Run `destroy.sh` before running it again.
- The emulator is for development only: do not use it to test security.
