# workloads/identity

AWS resources for DevMoto identity (Keycloak), shop_docs ADR-0019. A sibling of
`commerce-intel/`; nothing here touches `eks/` or `networking/` except by reading their
outputs.

| Unit | What | Lifecycle |
|---|---|---|
| `certificate` | ACM certificate for the four hostnames; outputs `validation_records` to add by hand to `devmoto.us` (management account) | **retained** |
| `edge` | Public ALB `devmoto-edge` + WAF `devmoto-edge-paths` (source allow-list, encoded-path refusal), allow-list listener rules, target groups `kc-*`/`app-*` | **disposable**: created on `up`, destroyed on `down` |
| `dns` | Alias A records `auth.`/`app.devmoto.us` (+ `.staging`) → the current ALB, in the management account's `devmoto.us` zone through role `eks-prod-devmoto-edge-records` (landingzone; may change only those four names) | **disposable**, with `edge` |
| `ses` | SES identity `auth.devmoto.us` (DKIM, `mail.auth.devmoto.us` MAIL FROM), SMTP sender users (no keys); outputs `dns_records` to add by hand | **retained** |
| `secrets/{prod,staging}/*` | Empty Secrets Manager shells, populated by `scripts/keycloak/*` | **retained** |
| `ecr/*` | `identity/keycloak`, `identity/keycloak-reconciler` | **retained** |
| `github_push`, `github_verify` | GitHub OIDC roles: push images; read the staging fixture | **retained** |
| `pod_identity/*` | One role per workload, `GetSecretValue` on its own secrets only | disposable (cluster-scoped) |

Also outside this directory: `eks/addons/aws_load_balancer_controller/` (TargetGroupBinding
only, no load-balancer creation rights) and `eks/ingress/alb_to_nodes` (ALB SG → NodePort
range on the node SGs; disposable).

Scripts (`scripts/keycloak/`):

| Script | Effect |
|---|---|
| `rds-preflight.sh` | read-only suitability report |
| `db-bootstrap.sh` | database, role and credentials |
| `populate-secrets.sh` | client secrets, bootstrap admin, session key |
| `ses-smtp-credentials.sh` | SMTP password into Secrets Manager |

No secret value is ever in Terraform state.

**Source allow-list (2026-12-14).** All four hostnames answer only the addresses in SSM
parameter `/eks-prod/edge/allowed-sources` (kept out of Git) plus the eks-prod NAT gateways'
current IPs (in-cluster callers such as the app reaching its issuer); everyone else gets
403 "Forbidden". Change it with `scripts/edge/allowed-sources.sh`: `set [addr...]` replaces the
list, `add [addr...]` appends, `remove addr...` drops (it won't empty the list); no
address = this machine's public IPv4. It also updates the live IP set, so no apply is
needed. Consequence: GitHub-hosted runners can't reach the hostnames, so shop_keycloak's
`postdeploy-staging` workflow fails by design; run `make verify-postdeploy` from an
allowed address instead.

**Applied 2026-12-12:** `certificate` (ISSUED), `edge` (ALB
`devmoto-edge-865830531.us-east-1.elb.amazonaws.com`, WAF `devmoto-edge-paths`) and `ses`.
Their DNS records are in `devmoto.us`. Everything else here is not applied yet.

**DNS.** `devmoto.us` lives in the management account. The four hostname records are
managed by `dns` through a role that can change only those names (A/AAAA); everything
else in the zone is added by hand: `certificate`'s `validation_records` and `ses`'s
`dns_records`. See shop_keycloak docs/operations.md §1 step 3a. Since 2026-12-13 the
edge is ephemeral (shop_docs ADR-0019 amendment): the ALB's DNS name changes on every
`up`, and `dns` follows it.
