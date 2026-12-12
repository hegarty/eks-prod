#!/usr/bin/env bash
# Creates an access key for the environment's SES sender user (created by
# workloads/identity/ses, which deliberately creates no keys), derives the
# SES SMTP password from it (AWS SigV4 SMTP algorithm), and writes
# {"username": <access key id>, "password": <smtp password>} to
# keycloak/<env>/smtp. The secret access key exists only in this process.
# With --rotate, older keys of that user are deleted after the new value is
# stored (restart nothing: the reconciler sets SMTP on its next run - re-run
# the keycloak-config Job, docs/operations.md).
#
#   ./scripts/keycloak/ses-smtp-credentials.sh prod|staging [--rotate]
set -euo pipefail
ENV=${1:-}; ROTATE=${2:-}
case "$ENV" in prod|staging) ;; *) echo "usage: $0 prod|staging [--rotate]" >&2; exit 2;; esac
export AWS_REGION=${AWS_REGION:-us-east-1}
[[ $(aws sts get-caller-identity --query Account --output text) == 868150784168 ]] || { echo "wrong AWS account" >&2; exit 1; }
USER_NAME=ses-smtp-keycloak-$ENV
SECRET=keycloak/$ENV/smtp

old=$(aws iam list-access-keys --user-name "$USER_NAME" --query 'AccessKeyMetadata[].AccessKeyId' --output text)
if [[ -n $old && $ROTATE != --rotate ]]; then echo "$USER_NAME already has a key ($old); pass --rotate" >&2; exit 1; fi

TMP=$(mktemp -d); chmod 700 "$TMP"; trap 'rm -rf "$TMP"' EXIT; umask 077
aws iam create-access-key --user-name "$USER_NAME" --output json > "$TMP/key.json"
python3 -I - "$TMP/key.json" "$AWS_REGION" > "$TMP/v" <<'PY'
import hashlib, hmac, base64, json, sys
k = json.load(open(sys.argv[1]))["AccessKey"]
def sign(key, msg): return hmac.new(key, msg.encode(), hashlib.sha256).digest()
sig = sign(("AWS4" + k["SecretAccessKey"]).encode(), "11111111")
for part in (sys.argv[2], "ses", "aws4_request", "SendRawEmail"):
    sig = sign(sig, part)
print(json.dumps({"username": k["AccessKeyId"], "password": base64.b64encode(b"\x04" + sig).decode()}))
PY
rm -f "$TMP/key.json"
aws secretsmanager put-secret-value --secret-id "$SECRET" --secret-string "file://$TMP/v" >/dev/null
echo "$SECRET written for $USER_NAME"
for k in $old; do aws iam delete-access-key --user-name "$USER_NAME" --access-key-id "$k"; echo "deleted old key $k"; done
