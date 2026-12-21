#!/usr/bin/env bash
# Try to delete the evidence clip version that an event points to.
# Inside the retention period this must fail with AccessDenied.
# Usage: source ../emulator/env.sh PORT && ./delete-evidence.sh EVENT_ID
set -euo pipefail
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
REF=$(aws dynamodb get-item --table-name operational-events --key "{\"event_id\":{\"S\":\"${1:?usage: delete-evidence.sh EVENT_ID}\"}}" \
  --query 'Item.evidence_ids.L[0].S' --output text)          # bucket/key#versionId
REST=${REF#*/}
echo "deleting $REF"
aws s3api delete-object --bucket "${REF%%/*}" --key "${REST%#*}" --version-id "${REST#*#}"
