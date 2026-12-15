#!/usr/bin/env bash
# Manages the DevMoto edge source allow-list (shop_docs ADR-0019): the SSM
# parameter identity/edge reads, and - when the edge exists - its live WAF IP
# set, so a new home IP works immediately without a Terraform apply.
# Run by a human with an SSO session (AWS_PROFILE, default tsh-eks-prod).
#
#   ./scripts/edge/allowed-sources.sh show            # parameter + live IP set
#   ./scripts/edge/allowed-sources.sh set             # this machine's public IPv4
#   ./scripts/edge/allowed-sources.sh set 203.0.113.7 198.51.100.0/24   # replace the list
#   ./scripts/edge/allowed-sources.sh add [addr...]  # append (none = this machine)
#   ./scripts/edge/allowed-sources.sh remove addr... # drop; refuses to empty the list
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
  if [[ $id == None ]]; then echo "WAF IP set $IPSET: (not found: edge down or allow-list not applied yet)"; return; fi
  printf 'WAF IP set %s: ' "$IPSET"
  aws wafv2 get-ip-set --scope REGIONAL --name "$IPSET" --id "$id" --query 'IPSet.Addresses' --output text
}

my_ip() { curl -fsS --max-time 10 https://checkip.amazonaws.com | tr -d '[:space:]'; }

# normalize addr... -> prints one validated CIDR per line (bare address -> /32)
normalize() {
  local a
  for a in "$@"; do
    [[ $a == */* ]] || a="$a/32"
    [[ $a =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]{1,2})$ ]] && ((BASH_REMATCH[2] >= 8 && BASH_REMATCH[2] <= 32)) \
      || { echo "refusing '$a': IPv4 address or CIDR with prefix /8../32 only" >&2; return 1; }
    echo "$a"
  done
}

# current parameter entries, one per line (nothing if missing)
current() {
  aws ssm get-parameter --name "$PARAM" --query Parameter.Value --output text 2>/dev/null | tr ',' '\n' | sed '/^$/d' || true
}

# write_list cidr... : parameter, then (if deployed) the live IP set + NAT IPs
write_list() {
  (($# > 0)) || { echo "refusing to write an empty list (the edge would fail closed)" >&2; exit 1; }
  local norm=() a seen=" "
  for a in "$@"; do [[ $seen == *" $a "* ]] || { norm+=("$a"); seen+="$a "; }; done
  local value; value=$(IFS=,; echo "${norm[*]}")
  aws ssm put-parameter --name "$PARAM" --type String --overwrite --value "$value" \
    --description "DevMoto edge WAF source allow-list (comma-separated IPv4/CIDR); read by eks-prod identity/edge" >/dev/null
  echo "parameter $PARAM = $value"

  local id; id=$(ipset_id)
  if [[ $id == None ]]; then echo "WAF IP set $IPSET not found (edge down, or allow-list not applied yet): the next apply of identity/edge uses the new list"; return; fi
  local nats; nats=$(aws ec2 describe-nat-gateways --filter Name=state,Values=available "Name=tag:Name,Values=$NAT_NAME" \
    --query 'NatGateways[].NatGatewayAddresses[].PublicIp' --output text)
  local all=("${norm[@]}") n
  for n in $nats; do [[ $seen == *" $n/32 "* ]] || all+=("$n/32"); done
  local token; token=$(aws wafv2 get-ip-set --scope REGIONAL --name "$IPSET" --id "$id" --query LockToken --output text)
  aws wafv2 update-ip-set --scope REGIONAL --name "$IPSET" --id "$id" --lock-token "$token" \
    --description "Source addresses allowed to reach devmoto-edge (from SSM $PARAM)" \
    --addresses "${all[@]}" >/dev/null
  echo "WAF IP set $IPSET = ${all[*]} (includes NAT: ${nats:-none})"
  echo "takes effect within about a minute"
}

args_or_me() { # prints the arguments, or this machine's IP if none
  if (($# == 0)); then local me; me=$(my_ip); echo "this machine's public IPv4: $me" >&2; echo "$me"; else printf '%s\n' "$@"; fi
}

cmd_set() {
  local new; new=$(normalize $(args_or_me "$@")) || exit 1
  # shellcheck disable=SC2086
  write_list $new
}

cmd_add() {
  local new; new=$(normalize $(args_or_me "$@")) || exit 1
  # shellcheck disable=SC2046,SC2086
  write_list $(current) $new
}

cmd_remove() {
  (($# > 0)) || { echo "remove: name the address(es) to drop" >&2; exit 2; }
  local drop; drop=$(normalize "$@") || exit 1
  local keep=() c missing
  for c in $(current); do grep -qxF "$c" <<<"$drop" || keep+=("$c"); done
  for c in $drop; do current | grep -qxF "$c" || missing+="$c "; done
  [[ -z ${missing:-} ]] || echo "not in the list (ignored): $missing"
  write_list "${keep[@]+"${keep[@]}"}"
}

case "${1:-}" in
  show) show ;;
  set) shift; cmd_set "$@" ;;
  add) shift; cmd_add "$@" ;;
  remove) shift; cmd_remove "$@" ;;
  *) sed -n '2,18p' "$0"; exit 2 ;;
esac
