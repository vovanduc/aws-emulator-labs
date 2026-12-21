#!/usr/bin/env bash
# Print what is still left of this lab. After ./destroy.sh every line must say 0.
# Usage: source ../emulator/env.sh PORT && ./leftovers.sh
set -uo pipefail
: "${AWS_ENDPOINT_URL:?run: source ../emulator/env.sh PORT   (so the CLI talks to the emulator)}"
n() { printf '%-28s %s\n' "$1" "$(shift; "$@" 2>/dev/null)"; }
n "iot topic rules"       aws iot list-topic-rules --query 'length(rules)' --output text
n "location trackers"     aws location list-trackers --query 'length(Entries)' --output text
n "geofence collections"  aws location list-geofence-collections --query 'length(Entries)' --output text
n "lambda functions"      aws lambda list-functions --query 'length(Functions)' --output text
n "eventbridge rules"     aws events list-rules --query 'length(Rules)' --output text
n "sns topics"            aws sns list-topics --query 'length(Topics)' --output text
n "sqs queues"            aws sqs list-queues --query 'length(QueueUrls || `[]`)' --output text
n "dynamodb tables"       aws dynamodb list-tables --query 'length(TableNames)' --output text
n "iam roles (yours)"             aws iam list-roles --query 'length(Roles[?!starts_with(RoleName, `AWSServiceRole`)])' --output text
