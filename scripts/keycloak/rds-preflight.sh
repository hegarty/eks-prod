#!/usr/bin/env bash
# READ-ONLY suitability check of the shared RDS instance for Keycloak
# (shop_docs ADR-0019, "Database"). Changes nothing. Prints PASS/WARN/FAIL
# per check and exits non-zero on any FAIL.
#
#   eval "$(aws configure export-credentials --profile tsh-eks-prod --format env)"
#   ./scripts/keycloak/rds-preflight.sh [instance-id]
set -euo pipefail
ID=${1:-commerce-intel}
REGION=${AWS_REGION:-us-east-1}
export AWS_REGION=$REGION
fail=0
say() { printf '%-5s %s\n' "$1" "$2"; [[ $1 == FAIL ]] && fail=1 || true; }

acct=$(aws sts get-caller-identity --query Account --output text)
[[ $acct == 868150784168 ]] || { echo "FAIL  wrong account $acct (want 868150784168)"; exit 1; }

db=$(aws rds describe-db-instances --db-instance-identifier "$ID" --query 'DBInstances[0]' --output json)
j() { python3 -c "import json,sys;d=json.load(sys.stdin);print($1)" <<<"$db"; }

engine=$(j 'd["Engine"]'); ver=$(j 'd["EngineVersion"]'); major=${ver%%.*}
echo "instance $ID: $engine $ver, $(j 'd["DBInstanceClass"]'), $(j 'd["AllocatedStorage"]') GiB ($(j 'd.get("StorageType")')), AZ $(j 'd["AvailabilityZone"]'), Multi-AZ $(j 'd["MultiAZ"]')"
[[ $engine == postgres ]] && say PASS "engine postgres" || say FAIL "engine $engine is not postgres"
if (( major >= 14 && major <= 18 )); then say PASS "PostgreSQL $major is supported by Keycloak 26.8 (14.x-18.x)"; else say FAIL "PostgreSQL $major is outside Keycloak 26.8's supported 14.x-18.x"; fi
[[ $(j 'd["StorageEncrypted"]') == True ]] && say PASS "storage encrypted (KMS key $(j 'd.get("KmsKeyId","?").split("/")[-1]'))" || say FAIL "storage NOT encrypted"
[[ $(j 'd["PubliclyAccessible"]') == False ]] && say PASS "not publicly accessible" || say FAIL "publicly accessible"
br=$(j 'd["BackupRetentionPeriod"]'); (( br >= 7 )) && say PASS "automated backups: ${br} days (PITR window), latest restorable $(j 'd.get("LatestRestorableTime","?")')" || say WARN "backup retention only ${br} days"
[[ $(j 'd["DeletionProtection"]') == True ]] && say PASS "deletion protection on" || say WARN "deletion protection off"
[[ $(j 'd["MultiAZ"]') == True ]] && say PASS "Multi-AZ" || say WARN "single-AZ (ADR-0006): an AZ outage stops sign-in until RDS recovers - accepted MVP trade-off"
say INFO "server CA: $(j 'd.get("CACertificateIdentifier","?")') (bundle pinned in the Keycloak image covers all RDS CAs)"
say INFO "minor upgrades: auto=$(j 'd["AutoMinorVersionUpgrade"]'), maintenance window $(j 'd["PreferredMaintenanceWindow"]'), backup window $(j 'd["PreferredBackupWindow"]')"

pg=$(j 'd["DBParameterGroups"][0]["DBParameterGroupName"]')
params=$(aws rds describe-db-parameters --db-parameter-group-name "$pg" --query 'Parameters[?ParameterName==`rds.force_ssl` || ParameterName==`max_connections` || ParameterName==`password_encryption`].[ParameterName,ParameterValue]' --output text)
echo "parameter group $pg:"; sed 's/^/      /' <<<"$params"
force=$(awk '$1=="rds.force_ssl"{print $2}' <<<"$params")
[[ $force == 1 ]] && say PASS "rds.force_ssl=1 (TLS required server-side)" || say WARN "rds.force_ssl=$force - Keycloak still uses verified TLS (db-tls-mode=verify-server); enforcing server-side is an instance-wide change, not made here"

end=$(date -u +%Y-%m-%dT%H:%M:%SZ); start=$(date -u -v-14d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '14 days ago' +%Y-%m-%dT%H:%M:%SZ)
metric() { aws cloudwatch get-metric-statistics --namespace AWS/RDS --metric-name "$1" --dimensions Name=DBInstanceIdentifier,Value="$ID" \
  --start-time "$start" --end-time "$end" --period 3600 --statistics "$2" --query "max(Datapoints[].$2)" --output text 2>/dev/null || echo None; }
minm() { aws cloudwatch get-metric-statistics --namespace AWS/RDS --metric-name "$1" --dimensions Name=DBInstanceIdentifier,Value="$ID" \
  --start-time "$start" --end-time "$end" --period 3600 --statistics Minimum --query "min(Datapoints[].Minimum)" --output text 2>/dev/null || echo None; }
echo "last 14 days:"
echo "      peak connections:      $(metric DatabaseConnections Maximum)"
echo "      peak CPU %:            $(metric CPUUtilization Maximum)"
echo "      min freeable memory:   $(minm FreeableMemory) bytes"
echo "      min free storage:      $(minm FreeStorageSpace) bytes"
echo "      min CPU credit balance: $(minm CPUCreditBalance)"
cat <<'TXT'
Keycloak's own demand on this instance (ADR-0019): prod 2 pods x pool 10 +
staging 2 pods x pool 5 = at most 30 connections, plus a few for the staging
app. Compare with max_connections above (db.t4g.micro: roughly 80-90 usable).
If peak connections + 30 approaches max_connections, or the CPU credit
balance regularly falls toward zero, resize the instance (an RDS-wide change,
reviewed separately) or move Keycloak to its own instance.
TXT
exit $fail
