#!/usr/bin/env bash
# Node.js SDK check: with and without NODE_EXTRA_CA_CERTS, and S3 via localhost.
# Usage: 01-getting-started/node/run.sh [PORT]
PORT="${1:-9297}"
cd "$(dirname "$0")"
source ../../emulator/env.sh "$PORT"
echo "## 1. NODE_EXTRA_CA_CERTS=$NODE_EXTRA_CA_CERTS"
node check.mjs
echo; echo "## 2. NODE_EXTRA_CA_CERTS unset"
env -u NODE_EXTRA_CA_CERTS node check.mjs
echo; echo "## 3. endpoint https://localhost:$PORT (S3 bucket name moves into the host name)"
AWS_ENDPOINT_URL="https://localhost:$PORT" node check.mjs
