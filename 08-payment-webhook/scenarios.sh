#!/usr/bin/env bash
# Usage: source ../emulator/env.sh PORT && ./deploy.sh && ./scenarios.sh [retry] [batch] [race]
set -euo pipefail
cd "$(dirname "$0")"
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
exec ../.venv/bin/python -u scenarios.py "$@"
