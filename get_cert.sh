#!/bin/bash
set -euo pipefail

check_env_variable() {
  if [ -z "${!1:-}" ]; then
    echo "Error: $1 environment variable is not set."
    exit 1
  fi
}

check_env_variable "EMAIL"
check_env_variable "DOMAIN"
check_env_variable "CERT_SECRET_NAME"
check_env_variable "KUBECONFIG"

ACME_HOME="${ACME_HOME:-/tmp/acme}"
WEB_ROOT="${WEB_ROOT:-/tmp/acme-webroot}"
HTTP_PORT="${HTTP_PORT:-8080}"
ACME_SERVER="${ACME_SERVER:-letsencrypt_test}"
NAMESPACE=$(cat /var/run/secrets/kubernetes.io/serviceaccount/namespace)

mkdir -p "$WEB_ROOT/.well-known/acme-challenge"

echo "===== Starting HTTP server ====="
python3 -m http.server "$HTTP_PORT" --directory "$WEB_ROOT" &
SERVER_PID=$!

cleanup() {
  kill "$SERVER_PID" 2>/dev/null || true
}
trap cleanup EXIT

echo "Waiting for temporary HTTP server..."
until curl -fs "http://127.0.0.1:${HTTP_PORT}/" >/dev/null; do
  sleep 1
done

echo "===== Starting acme.sh ====="

FIRST_DOMAIN=$(echo "$DOMAIN" | cut -d':' -f1)

ACME_DOMAINS=""
IFS=':' read -ra DOMAIN_ARRAY <<< "$DOMAIN"
for domain in "${DOMAIN_ARRAY[@]}"; do
  ACME_DOMAINS+=" -d $domain"
done

if /opt/acme/acme.sh \
  --register-account -m "$EMAIL" \
  --home "$ACME_HOME" \
  --issue -f \
  ${ACME_DOMAINS} \
  --server "$ACME_SERVER" \
  -w "$WEB_ROOT"; then
  echo "acme.sh completed successfully."
else
  echo "Error: acme.sh failed."
  exit 1
fi

CERT_PATH="$ACME_HOME/${FIRST_DOMAIN}_ecc/fullchain.cer"
KEY_PATH="$ACME_HOME/${FIRST_DOMAIN}_ecc/${FIRST_DOMAIN}.key"

echo "===== Certificate files ====="
ls -l "$CERT_PATH" "$KEY_PATH"
head -n 5 "$CERT_PATH"

echo "===== Updating TLS Secret ====="

echo "KUBECONFIG=$KUBECONFIG"
ls -l "$KUBECONFIG"
/opt/kubectl config current-context

if [[ -f "$CERT_PATH" && -f "$KEY_PATH" ]]; then
  /opt/kubectl \
    -n "$NAMESPACE" \
    create secret tls "$CERT_SECRET_NAME" \
    --cert="$CERT_PATH" \
    --key="$KEY_PATH" \
    --dry-run=client -o yaml | \
    /opt/kubectl --kubeconfig "$KUBECONFIG" apply -f -
else
  echo "Error: $CERT_PATH or $KEY_PATH does not exist."
  exit 1
fi