#!/usr/bin/env bash
# Print the operational-events table, one compact JSON object per event.
# Usage: source ../emulator/env.sh PORT && ./show-events.sh
set -euo pipefail
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
aws dynamodb scan --table-name operational-events --output json | jq -c '.Items[] | del(.evidence_ids) | map_values(.[])
  | {event_id, resource_id, verification_status, duration_seconds, affected_workers, estimated_cost, currency} | with_entries(select(.value != null))'
