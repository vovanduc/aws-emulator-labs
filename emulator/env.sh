# Point the AWS CLI and SDKs in this shell at the emulator on PORT (default 9297).
# Usage: source emulator/env.sh [PORT]
EMU_PORT="${1:-9297}"
EMU_DIR="$HOME/.aws/emulator/$EMU_PORT"
export AWS_ENDPOINT_URL="https://127.0.0.1:$EMU_PORT"
export AWS_SHARED_CREDENTIALS_FILE="$EMU_DIR/emulator_credentials"
export AWS_CONFIG_FILE="$EMU_DIR/config"
export AWS_CA_BUNDLE="$EMU_DIR/ca.pem"
export NODE_EXTRA_CA_CERTS="$EMU_DIR/ca.pem"
export AWS_EC2_METADATA_DISABLED=true
export AWS_DISABLE_HOST_PREFIX_INJECTION=true
export AWS_REGION=us-east-1
export AWS_DEFAULT_REGION=us-east-1
# Real credentials in the environment win over the emulator's file; drop them.
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_PROFILE

for _ in $(seq 30); do
  curl -sf --cacert "$AWS_CA_BUNDLE" "$AWS_ENDPOINT_URL/__admin/health" >/dev/null 2>&1 && break
  sleep 1
done
aws sts get-caller-identity --query Account --output text | grep -qx 000000000000 \
  || { echo "env.sh: not talking to the emulator on port $EMU_PORT" >&2; return 1; }
