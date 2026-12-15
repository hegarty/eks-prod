#!/usr/bin/env bash
# Manages the DevMoto edge source allow-list (shop_docs ADR-0019): the SSM
# parameter identity/edge reads, and - when the edge exists - its live WAF IP
# set, so a new home IP works immediately without a Terraform apply.
# Run by a human with an SSO session (AWS_PROFILE, default tsh-eks-prod).
#
#   ./scripts/edge/allowed-sources.sh show            # parameter + live IP set
#   ./scripts/edge/allowed-sources.sh set             # this machine's public IPv4
#   ./scripts/edge/allowed-sources.sh set 203.0.113.7 198.51.100.0/24
#
# What it changes (nothing else):
#   - SSM String parameter /eks-prod/edge/allowed-sources (comma-separated)
#   - if present, WAF IP set devmoto-edge-allowed-sources: those addresses
#     plus the current public IPs of the eks-prod NAT gateways (as Terraform
#     computes them), so in-cluster callers keep working.
# Addresses are never committed; they are printed only to your terminal.
set -euo pipefail
export AWS_PROFILE=${AWS_PROFILE:-tsh-eks-prod}
export AWS_REGION=us-east-1
PARAM=/eks-prod/edge/allowed-sources
IPSET=devmoto-edge-allowed-sources
NAT_NAME='eks-prod-nat_*'

ipset_id() { aws wafv2 list-ip-sets --scope REGIONAL --query "IPSets[?Name=='$IPSET'].Id | [0]" --output text; }

show() {
  printf 'parameter %s: ' "$PARAM"
  aws ssm get-parameter --name "$PARAM" --query Parameter.Value --output text 2>/dev/null || echo "(missing)"
  local id; id=$(ipset_id)
  if [[ $id == None ]]; then echo "WAF IP set $IPSET: (edge not deployed)"; return; fi
  printf 'WAF IP set %s: ' "$IPSET"
  aws wafv2 get-ip-set --scope REGIONAL --name "$IPSET" --id "$id" --query 'IPSet.Addresses' --output text
}

set_list() {
  local addrs=("$@")
  if ((${#addrs[@]} == 0)); then
    addrs=("$(curl -fsS --max-time 10 https://checkip.amazonaws.com | tr -d '[:space:]')")
    echo "this machine's public IPv4: ${addrs[0]}"
  fi
  local norm=() a
  for a in "${addrs[@]}"; do
    [[ $a == */* ]] || a="$a/32"
    [[ $a =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]{1,2})$ ]] && ((BASH_REMATCH[2] >= 8 && BASH_REMATCH[2] <= 32)) \
      || { echo "refusing '$a': IPv4 address or CIDR with prefix /8../32 only" >&2; exit 1; }
    norm+=("$a")
  done
  local value; value=$(IFS=,; echo "${norm[*]}")
  aws ssm put-parameter --name "$PARAM" --type String --overwrite --value "$value" \
    --description "DevMoto edge WAF source allow-list (comma-separated IPv4/CIDR); read by eks-prod identity/edge" >/dev/null
  echo "parameter $PARAM = $value"

  local id; id=$(ipset_id)
  if [[ $id == None ]]; then echo "edge not deployed: the next 'eks-lifecycle up' uses the new list"; return; fi
  local nats; nats=$(aws ec2 describe-nat-gateways --filter Name=state,Values=available "Name=tag:Name,Values=$NAT_NAME" \
    --query 'NatGateways[].NatGatewayAddresses[].PublicIp' --output text)
  local all=("${norm[@]}") n
  for n in $nats; do all+=("$n/32"); done
  local token; token=$(aws wafv2 get-ip-set --scope REGIONAL --name "$IPSET" --id "$id" --query LockToken --output text)
  aws wafv2 update-ip-set --scope REGIONAL --name "$IPSET" --id "$id" --lock-token "$token" \
    --description "Source addresses allowed to reach devmoto-edge (from SSM $PARAM)" \
    --addresses "${all[@]}" >/dev/null
  echo "WAF IP set $IPSET = ${all[*]} (includes NAT: ${nats:-none})"
  echo "takes effect within about a minute"
}

case "${1:-}" in
  show) show ;;
  set) shift; set_list "$@" ;;
  *) sed -n '2,16p' "$0"; exit 2 ;;
esac
