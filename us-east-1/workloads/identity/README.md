# workloads/identity

AWS resources for DevMoto identity (Keycloak), shop_docs ADR-0019. A sibling of
`commerce-intel/`; nothing here touches `eks/` or `networking/` except by reading their
outputs.

| Unit | What | Lifecycle |
|---|---|---|
| `certificate` | ACM certificate for the four hostnames; outputs `validation_records` to add by hand to `devmoto.us` (management account) | **retained** |
| `edge` | Public ALB `devmoto-edge`, allow-list listener rules, target groups `kc-*`/`app-*`; outputs `dns_records` (hostname CNAMEs) to add by hand | **retained**, deletion protection |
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

**Applied 2026-12-12:** `certificate` (ISSUED), `edge` (ALB
`devmoto-edge-865830531.us-east-1.elb.amazonaws.com`, WAF `devmoto-edge-paths`) and `ses`.
Their DNS records are in `devmoto.us`. Everything else here is not applied yet.

**DNS is manual.** `devmoto.us` lives in the management account, and nothing here writes
to it. Order: apply `certificate` → add its `validation_records` → apply `edge` and `ses`
→ add their `dns_records`. See shop_keycloak docs/operations.md §1 step 3a.
