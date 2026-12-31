# SESSION.md — running context for Claude

Read this first if picking up this project cold. This cluster went from
"nothing applied" to a fully applied platform layer in one long session
(2026-11-22 through 2026-11-27), then got Karpenter observability, working
spot capacity, and Redpanda placement protection on 2026-11-28 (see
"Karpenter: observability, spot, and over-provisioning" below) — almost
every real bug below was found by
actually running `eks-lifecycle` against live AWS, not by code review. Full
blow-by-blow is in the conversation history; this file is the durable
summary.

**As of 2026-11-28 evening the cluster is routinely disposable**: `eks-lifecycle
down` / `up` tears down and rebuilds the cluster, nodes, NAT and everything
in-cluster, in parallel, with no human steps, and every stateful workload
re-attaches to its original EBS data. See "Automated teardown / rebuild"
directly below before touching storage, namespaces, or ordering.

## Automated teardown / rebuild (2026-11-28)

**Run it — normally via CodePipeline (2026-11-30)**:
`aws codepipeline start-pipeline-execution --name eks-lifecycle-down` /
`--name eks-lifecycle-up`. The pipelines (defined in the public
`hegarty/eks-lifecycle` repo's `infra/`, modules `eks_lifecycle/*` in
`hegarty/terraform`) clone THIS repo's `main` over HTTPS and run
`eks-lifecycle` in CodeBuild, then a read-only Verify stage. Schedules exist
but are **disabled**; failures alert to SNS `eks-lifecycle-pipeline-alerts`
(no subscriber yet). Implications for this repo:
- Whatever is on `main` is what the pipelines apply with near-admin rights
  — keep using PRs; the rulesets are the control.
- The CodeBuild roles get cluster access from `access_entries/automation`
  (admin) and `access_entries/automation_readonly` (view), recreated every
  `up` and ordered like `access_entries/users`.
- The platform role is denied, regardless of admin rights: deleting volumes
  tagged `persistent=true`, RDS, buckets, tables, secrets or KMS keys,
  identity-plane changes, and other regions. A new unit that needs any of
  those in `down` won't work from the pipeline; make it retained instead.
- Full pipeline run log and the five bugs it found: `hegarty/eks-lifecycle`
  `SESSION.md`, "Pipeline validation".

From a laptop it's still `./eks-lifecycle down --non-interactive --confirm
eks-prod` / `./eks-lifecycle up --yes` in `hegarty/eks-lifecycle` (export
role credentials first, see below). Both paths share one DynamoDB lock, so
they can't overlap.

**Ephemeral** (destroyed by `down`): EKS cluster, system node group, all
Karpenter nodes, NAT gateway + EIP, IGW, route tables, cluster/node IAM,
security groups, access entries, Pod Identity associations, every Helm
release and Kubernetes object.
**Persistent** (retained): EBS data volumes, VPC/subnets, RDS, S3, ECR,
Secrets Manager, budgets, CloudWatch log groups, the spot service-linked
role.

**How data survives** (do not break this):
- `eks/persistent/ebs_volumes` owns the 5 data volumes (Redpanda 20Gi; Loki,
  Tempo, Prometheus 10Gi; Grafana 2Gi; all `us-east-1a`, unencrypted). They
  were *imported* from the original CSI-created volumes — same data.
  Module `ebs/persistent_volumes` hard-codes `prevent_destroy`.
- `eks/storage/static_pvs` (module `eks/static_persistent_volumes` v1.1.0)
  creates, per cluster, a PV per volume pre-bound (`claimRef`) to the exact
  PVC name each chart creates, plus the **`ebs-static`** StorageClass
  (`kubernetes.io/no-provisioner`). The workloads' PVCs MUST request
  `ebs-static` (set in redpanda/loki/tempo/kube_prometheus_stack). Never
  point them back at `gp3`: with a provisioning class, the scheduler put
  Prometheus in us-east-1b while its PV bound in 1a — unattachable.
- Renaming a release or bumping a chart can change a PVC name → the PV
  stops matching → a NEW empty volume. After either, check
  `kubectl get pvc -A` shows the `static_pvs` PV names.
- `eks/addons/observability_namespace` (module `eks/namespace_with_secrets`)
  owns the `observability` namespace and re-creates
  `grafana-admin-credentials` from Secrets Manager `eks-prod/grafana-admin`
  (the old `kubectl create secret` step is gone). Change the Grafana
  password there, not in-cluster.

**Ordering** lives in `eks-lifecycle/lifecycle.yaml` `extra_depends_on`,
every edge commented. Parallelism exposed several requirements that had only
held by alphabetical luck — read that file before adding a unit. Rule of
thumb: anything in-cluster depends on Cilium; anything talking to the API
depends on `access_entries/users`; anything with AWS creds in-cluster
depends on `pod_identity_agent`; anything with persistent data depends on
`static_pvs`, `ebs_csi/addon` and `manifest:karpenter-crds`. A new
account-scoped or data-holding unit also needs `foundation`/`retain` there,
or the next `down` destroys it.

**cert-manager webhook runs `hostNetwork` on port 10260**: Cilium is in
overlay mode (pod IPs `10.244.0.0/16`) and the EKS control plane can't
reach pod-IP webhooks. It only ever worked because cert-manager used to
install *before* Cilium. Any future admission webhook (e.g. an app's
validating webhook) has the same problem.

**Cycle results**: see the "Cycle log" subsection appended at the end of
this section.

**Safety net**: EBS snapshots of all 5 volumes taken before the first
cycle (tag `purpose=eks-lifecycle-pre-automation-safety`). Delete them
after a few clean cycles.

### Cycle log

- **Cycle 1 down** (2026-11-28 17:29–17:45 UTC, `--parallelism 8`): **clean**,
  40/40 steps, ~15 min. Verified after: no cluster, NAT, EIP, EC2 or stray
  ENIs; all 5 data volumes `available`; RDS/VPC/log groups/secrets intact.
  Long poles were AWS-side: node group deletion 8.6 min, cluster 3.8 min.
- **Cycle 1 up** (17:45–18:07): 52/53 steps. All 5 PVCs bound to the
  ORIGINAL volumes; a Redpanda marker message written before the teardown
  read back intact; Grafana secret restored (hash-identical). Two bugs found
  and fixed (both in this PR): cert-manager webhook unreachable from the
  control plane (→ `hostNetwork`), and Prometheus scheduled in the wrong AZ
  (→ `ebs-static` no-provisioner class). Prometheus repaired in place by
  deleting its pod.
- **Cycle 2 down** (18:11 → 21:57 UTC): **failed, cluster left
  half-torn-down.** Two causes. (1) The laptop slept mid-run: per-step
  durations are short, but wall-clock gaps between steps are hours, and two
  steps (`networking/internet_gateway`, `eks/iam/node_role`) failed with
  `RequestError: send request failed` across the sleep; the SSO session then
  expired. (2) Real bug: destroying `eks/storage/static_pvs` hung on the
  `kubernetes.io/pv-protection` finalizer — StatefulSet PVCs survive
  `helm uninstall`, so Redpanda's PVC still held its PV. Cycle 1 never hit it
  because static_pvs had no state yet. Fixed in eks-lifecycle: a pre-teardown
  hook deletes the PVCs bound to `eks-prod/persistent=true` PVs before that
  unit is destroyed (PVs are Retain — no data touched).
- **Recovery down** (2026-11-29 02:11–02:18 UTC, after a fresh SSO login):
  finishing cycle 2's half-done teardown surfaced three re-run problems, all
  fixed in eks-lifecycle `e10572d`: concurrent SSO credential refreshes
  failing (`GetRoleCredentials ... StatusCode: 0` → retried as transient;
  and run with exported role credentials, see below); destroy-planning a
  unit whose dependencies were already destroyed (Terragrunt can't parse it
  → `down` now reads the unit's S3 state and skips it if empty); and
  `kubectl delete` failing on already-removed Karpenter CRDs (→ treated as
  already deleted). The PVC-release hook worked live (Redpanda's PVC
  released, `static_pvs` destroyed in 13s). Final run: **40/40, 0 failures**;
  no cluster, NAT, EIP or EC2 left; 5 data volumes `available`.
- **Recovery up** (02:18–02:40 UTC): **53/53, 0 failures, 0 retries, 22 min.**
  cert-manager installed in 1m3s (hostNetwork fix validated). All 5 PVCs
  Bound via `ebs-static` to the original 5 volume IDs, every stateful pod in
  us-east-1a (no-provisioner fix validated). Verified data across BOTH
  teardowns: Redpanda marker `persist-check-1795886973` read back; Grafana
  login with the Secrets-Manager-restored credentials (HTTP 200) against its
  persisted DB, Karpenter dashboard present; Prometheus still answers queries
  for 2026-11-28 09:00 and 17:00 UTC. Container logs (per-node streams) and
  Kubernetes Events (5/5 for a test pod) reaching CloudWatch.

**Laptop runs — use exported credentials**: with an SSO profile, every
concurrent Terraform process refreshes SSO credentials itself, and some
fail under concurrency. Export once instead:
```bash
eval "$(aws configure export-credentials --profile tsh-eks-prod --format env)"
unset AWS_PROFILE; export AWS_REGION=us-east-1
cd ~/projects/hegarty/eks-lifecycle
./eks-lifecycle down --non-interactive --confirm eks-prod
./eks-lifecycle up --yes
aws eks update-kubeconfig --name eks-prod --profile tsh-eks-prod   # see note
```
Note: `up` rewrites the kubeconfig entry with whatever credentials it ran
with; after a run without `AWS_PROFILE`, re-run `update-kubeconfig` with
`--profile` so plain-shell `kubectl` keeps working. Both commands are safe
to re-run after any interruption.

## What this project is

Terragrunt config for `eks-prod` — a dedicated, shared EKS cluster (account
`868150784168`), built to host `commerce-intel` and future unrelated
workloads. See `README.md` for the architecture/layout and `ROADMAP.md` for
the account-level plan (and its link to `hegarty/landingzone`'s Phase 3 for
the org-wide centralized-ingress/egress picture — a separate, not-yet-started
initiative).

Brought up and operated via [`hegarty/eks-lifecycle`](https://github.com/hegarty/eks-lifecycle)
(a separate repo, still local-only — never pushed to GitHub). See that
repo's own `SESSION.md` for the orchestrator-level bug found and fixed
during this same session.

## Current infrastructure state (as of 2026-11-28)

**Live and healthy**: VPC/networking, EKS cluster (`eks-prod`, k8s 1.37),
IAM, security groups, static system node group (`t4g.xlarge`, resized up
from `t4g.medium`), Cilium, cert-manager, `eks-pod-identity-agent`,
`aws-ebs-csi-driver`, gp3 StorageClass, Karpenter (controller + CRDs —
**actually working**, see note below), `kube-prometheus-stack`
(Prometheus/Grafana/Alertmanager), Loki, OTel Collector, and **the full
Redpanda stack — broker and console both**. `redpanda-console` was broken
for the entire 2026-11-22→2026-11-27 span (1,383 restarts at its worst) —
see "Resolved" below for the real root cause and fix, found via a genuine
cross-node Cilium/security-group investigation, not a chart bug.

**Full graph applied (2026-11-27 evening)**: `eks-lifecycle resume`
completed end to end. Verified live afterwards:
- Every Helm release is `deployed` (cert-manager, cilium, karpenter +
  karpenter-crd, kube-prometheus-stack, loki, otel-collector, redpanda,
  tempo — `tempo` installed for the first time on this run), all pods
  Running/Completed, both nodes `Ready`.
- `access_entries/karpenter_node` landed: `eks-prod-karpenter-node` is in
  `aws eks list-access-entries`, alongside `eks-prod_node-role` (nodes)
  and the `AWSReservedSSO_org-admin_…` role (users).
- `datadir-redpanda-0` survived the Redpanda reinstall (same PV, original
  age) — the broker reattached to its existing volume.

**Node fleet (as of 2026-11-28)**: the static system node group
(`t4g.xlarge`, on-demand) plus Karpenter's `eks-prod-default` NodePool,
which now launches **spot** first (on-demand fallback). At last check:
one spot `t9g.small` and one on-demand `t4g.medium` holding Redpanda. The
earlier "NodePool shows `NODES 0`" note was a `kubectl get` display quirk,
not a real gap — `.status.resources.nodes` reported 1, and the node it
looked like Karpenter didn't own (`ip-10-1-11-0`) was in fact NodeClaim
`eks-prod-default-zsx7d`. Verify node counts from NodeClaims, not the
NodePool printer column.

**Stuck `pending-install` Redpanda release (resolved 2026-11-27)**: the
first post-fix `resume` failed on `addons/redpanda` with `cannot re-use a
name that is still in use`. An earlier apply (2026-11-24 19:02) had been
killed before Helm finalized it, leaving release revision 1 at
`pending-install` (secret `sh.helm.release.v1.redpanda.v1`) — untracked by
Terraform state, but still holding the name, with its workloads running.
Fix: `helm uninstall redpanda -n redpanda` (the PVC is created by the
StatefulSet's volumeClaimTemplate, not Helm, so it survives), then
`eks-lifecycle resume`. If any addon apply is ever interrupted, check
`helm list -A -a` for `pending-*` releases before re-running.

**Correction to an earlier wrong call, recorded here so it isn't repeated**:
this session initially concluded "no published Karpenter version supports
this cluster's k8s 1.37" and deliberately abandoned dynamic node scaling in
favor of relying solely on the static node group. That conclusion was
**wrong** — Karpenter does provision real nodes on this cluster today (a
second node, `eks-prod-default-qc9dx`, was launched by it and is
`registered: true` / `initialized: true`). The `providers.version`
reconciler's "karpenter is not compatible with kubernetes version" error is
apparently non-fatal and doesn't block core provisioning. Karpenter chart
version is currently pinned at `1.6.1` (bumped twice today, from `1.0.8`).
Don't re-litigate "Karpenter can't work here" without re-checking first.

## Karpenter: observability, spot, and over-provisioning (2026-11-28)

**Observability (#15).** Prometheus was not scraping Karpenter at all.
`addons/kube_prometheus_stack` now ships, via the chart's `extraManifests`,
a `karpenter` ServiceMonitor (needs label `release=kube-prometheus-stack`
to match Prometheus' selector) and a Grafana dashboard ConfigMap built
from `dashboards/karpenter.json` → `/d/karpenter-overview/karpenter`.
Grafana has no ingress: `kubectl port-forward -n observability
svc/kube-prometheus-stack-grafana 3000:80`, admin creds in Secret
`grafana-admin-credentials`. Two escaping traps if you edit the dashboard:
- `extraManifests` is rendered through Helm `tpl`, so the JSON must never
  contain `{{`. Name series with `${__field.labels.X}` display names (and
  `label_replace(..., "series", ...)` for unlabelled series), not
  `{{label}}` legendFormat.
- Terragrunt passes inputs to Terraform as HCL expressions, so Grafana's
  `${var}` gets parsed as interpolation. `terragrunt.hcl` escapes `${` →
  `$${` on load (`replace(file(...), "$${", "$$$${")`; HCL only unescapes
  a `$${` sequence). Verify with `terraform show -json` on the plan, not
  the human-readable plan (which re-escapes `${` itself).

**Spot never worked until 2026-11-28 (#17).** The dashboard immediately
showed a launch error every ~5 minutes (888 total). Every spot `CreateFleet`
failed with `AuthFailure.ServiceLinkedRoleCreationNotPermitted`: the account
had no `AWSServiceRoleForEC2Spot`, and Karpenter's controller role can't
create it lazily. The NodePool silently fell back to on-demand, and
consolidation retried a spot replacement on every 5-minute cycle. Fixed by
creating the role from a new **account-scoped** unit,
`us-east-1/account/service_linked_roles` (module
`baseline/service_linked_roles/v1.0.0`). Account-wide resources go under
`us-east-1/account/`, never inside a cluster module — this role exists once
per account. Verified: a test pod got a spot `t9g.small` on the first try.
Spot discount on Graviton in us-east-1 was only ~25-45% (Karpenter's own
`karpenter_cloudprovider_instance_type_offering_price_estimate`), not the
70-90% often quoted; Savings Plans were deliberately deferred until the
baseline stabilises (~1 month of real workload).

**Over-provisioning (#18).** Every scale-up launched extra nodes (3 for 2
pods, then 3 for 1 pod). Each extra NodeClaim was created ~1s after the
previous node *registered*: new nodes carry Cilium's
`node.cilium.io/agent-not-ready:NoSchedule` until its agent runs, and with
no `startupTaints` Karpenter treated it as permanent and launched again.
Fixed by declaring it in `manifests/karpenter/nodepool.yaml`'s
`startupTaints` (applied via `kubectl`; effect must match what Cilium
applies). Verified: one pod → exactly one NodeClaim.

**Redpanda placement (#16).** Consolidation evicted the single broker twice
in ~12h. `addons/redpanda` now sets `statefulset.nodeSelector:
karpenter.sh/capacity-type=on-demand` (spot reclaims are involuntary and
unblockable) and `statefulset.podTemplate.annotations:
karpenter.sh/do-not-disrupt: "true"` (blocks consolidation/drift). The
chart PDB (`maxUnavailable: 1`) can't help on one replica, and `0` would
hang node-group drains. Recorded as an update in
`shop_docs/docs/adr/0005-single-node-redpanda-mvp.md`. **Current state to
expect**: Redpanda's node (`eks-prod-default-6qssp`, on-demand `t4g.medium`,
`us-east-1a`) shows `Drifted=True` since the #18 NodePool change, with a
recurring `DisruptionBlocked` event — that's the protection working, not a
fault. It gets replaced the next time the broker restarts for another
reason. Its EBS volume is pinned to `us-east-1a`, so the broker can only
ever run in 1a.

**Two bugs found along the way:**
- `root.hcl`'s remote-module fallback never worked (#17):
  `get_env("MODULE_SOURCE")` with no default *errors* when unset, so every
  unit failed on a checkout without `$MODULE_SOURCE`. Now
  `get_env("MODULE_SOURCE", "") != ""`. Fixing it exposed the real
  module-tag gap — see Next steps.
- `eks-lifecycle` discovers units via `terragrunt find`, and unlisted units
  default to `tier: disposable` — so the new account unit would have been
  **destroyed by a default `down`**. `lifecycle.yaml` now marks it
  `foundation`/`retain` (eks-lifecycle `1867cdc`). Any future
  account-scoped unit needs the same override.

## Resolved: redpanda-console's real root cause was never DNS — it was a security-group mismatch splitting the node fleet

What looked like a CoreDNS/`ndots` problem for most of this investigation
turned out, once traced all the way through, to be a completely different
layer: **Karpenter-launched nodes and the static system node group's node
were in two different, mutually-untrusting AWS security groups**, so pods
split across them could not reach each other over the network *at all* —
no DNS resolution, no raw IP connectivity, nothing. Every earlier DNS-shaped
symptom (bare Service names not resolving, a missing `EndpointSlice`) was a
downstream consequence of this, or in one case an artifact of investigating
a Helm release (`atomic = true`) that had already rolled itself back
mid-investigation — not a real, separate bug. Record of the full dead-end
and how it was ruled out is kept below for anyone re-deriving this; don't
repeat the DNS/`ndots` detour.

**The actual mechanism**:
- Karpenter's `EC2NodeClass` (`manifests/karpenter/ec2nodeclass.yaml`)
  selects security groups by tag: `securityGroupSelectorTerms: [{tags:
  {karpenter.sh/discovery: eks-prod}}]`. Only the custom, narrow SG this
  repo created (`us-east-1/eks/security_groups`, ingress limited to TCP
  443/10250 from the VPC CIDR) carried that tag.
- The static system node group's node uses a *different* SG entirely — the
  one EKS auto-creates per cluster (`vpc_config.cluster_security_group_id`,
  not something this repo's Terraform directly manages as a resource). That
  SG has one rule: all protocols/ports, self-referencing (`UserIdGroupPairs`
  → itself) — the standard AWS default, specifically meant to let
  control-plane/node/node traffic flow freely.
- Since Karpenter nodes were never members of that SG, that rule never
  covered them, and the narrow SG they *were* in had no VXLAN (UDP 8472)
  rule, nor anything referencing the other SG. Pods on nodes split across
  the two SGs were completely unreachable from each other — not flaky, not
  rate-limited, just structurally blocked at the ingress boundary on
  whichever side received the packet.
- Confirmed directly and precisely, in order: `cilium status`'s own
  `Cluster health: 1/2 reachable` (Cilium's built-in cross-node agent
  health-check, over the same VXLAN path real pod traffic uses) named the
  exact unreachable node; `aws ec2 describe-instances`/`describe-security-groups`
  then showed the two nodes' actual attached SGs and rules directly, no
  inference required.

**The fix**: tag the EKS-managed cluster security group with
`karpenter.sh/discovery = eks-prod` too, so Karpenter's existing selector
matches both SGs going forward. Implemented via a new `aws_ec2_tag` resource
in `hegarty/terraform`'s `eks/cluster` module (can't tag that SG via the
`aws_eks_cluster` resource's own `tags` block — AWS creates it as a side
effect, not something this module directly owns) — see that repo's own
changes below. Wired in via a new `cluster_security_group_tags` input on
`eks-prod`'s `us-east-1/eks/cluster/terragrunt.hcl`.

**What happened next, worth understanding as a Karpenter mechanism in its
own right**: tagging the SG does *not* retroactively reach already-running
EC2 instances — `securityGroupSelectorTerms` is only evaluated at launch
time. Nothing needed to be manually forced, though: Karpenter's **drift**
detection (one of its three built-in disruption mechanisms, alongside
expiration and consolidation) noticed that every existing `NodeClaim`'s
actual attached SGs no longer matched what a fresh launch would now
produce, and automatically replaced the *entire* Karpenter-managed fleet
(three nodes, all simultaneously) with no manual `kubectl delete nodeclaim`
needed. Confirmed directly via each new `NodeClaim`'s own Events:
`DisruptionLaunching ... Launching NodeClaim: Drifted`. Post-fix
verification: `aws ec2 describe-instances` on a freshly-launched node shows
both SGs attached; `cilium status` reports `Cluster health: 4/4 reachable`;
`redpanda-console` went to `1/1 Running` on the very next attempt after
1,383 prior restarts.

**The DNS/`ndots` dead end, for the record** (don't re-investigate this —
it was real evidence, pointing at the wrong layer, not a mistake to avoid
repeating methodologically):
- Per-pod StatefulSet DNS names (`redpanda-0.redpanda.redpanda.svc.cluster.local`)
  always resolved instantly — unsurprising in hindsight, since
  `redpanda-console` was never actually trying to reach a *different* node
  until it used the bare Service name.
- The bare headless-Service name (`redpanda.redpanda.svc.cluster.local`)
  returned an **authoritative NXDOMAIN** at one point — not a timeout, a
  confident "doesn't exist" from CoreDNS itself (`status: NXDOMAIN`, `aa`
  flag set, zone SOA in the `AUTHORITY` section). That specific result
  traced back to a vanished `EndpointSlice` — because the Helm release
  backing it had already fully uninstalled itself (`atomic = true`) while
  we were investigating; `helm list -n redpanda -a` came back completely
  empty mid-investigation. Lesson: confirm the thing you're debugging still
  exists before trusting evidence gathered minutes apart against it,
  especially with `atomic = true` in play.
- Raw IP connectivity (bypassing DNS entirely) timed out identically
  (`curl` exit 28, ~5.0s) on a *separately re-confirmed-stable* release —
  that's what actually ruled DNS out and pointed at the network layer
  underneath it instead.

## Real bugs found and fixed this session

All were genuine pre-existing issues, surfaced only by actually running
`eks-lifecycle` against real AWS — not introduced by this session's work.

**In `eks-prod` (this repo) — Terragrunt unit config:**
- `access_entries/users`, `access_entries/nodes` — missing `dependency` on
  `eks/cluster` (both now fixed; `nodes`'s policy-association logic also
  needed to become conditional, since `EC2_LINUX`-type access entries don't
  support policy associations at all — AWS rejects it outright).
- `addons/karpenter` — `repository` had a duplicated OCI path segment
  (`.../karpenter/karpenter` instead of `.../karpenter`).
- `addons/karpenter_crds` — **new unit**, didn't exist before. Karpenter
  ships CRDs as a separate chart from the controller; nothing installed
  them.
- `addons/pod_identity_agent` — **new unit**. The `eks-pod-identity-agent`
  EKS add-on was never installed at all, so Karpenter's (and everything
  else's) Pod Identity associations were inert — `NoCredentialProviders`.
- `addons/ebs_csi/{role,addon}` — **new units**. `aws-ebs-csi-driver` was
  never installed either. Every `storageClassName: gp3` PVC
  (`kube-prometheus-stack`, `loki`, `redpanda`) was stuck in
  `ExternalProvisioning` forever until this landed.
- `addons/kube_prometheus_stack`, `addons/loki`, `addons/redpanda`,
  `addons/tempo` — all four declared a `dependency "storage_class"` purely
  for ordering, but that module has zero outputs, which this Terragrunt
  version can't resolve at all (not even "not applied yet" — a hard
  parse-time failure). Converted to a `dependencies { paths = [...] }`
  block (ordering-only, no output resolution).
- `addons/loki` — missing `loki.storage.type = "filesystem"`. The chart's
  default is `s3` regardless of `schemaConfig.object_store`; without this,
  a template helper nil-panics on `bucketNames.chunks`.
- `addons/otel_collector` — missing `image.repository`. This chart
  stopped shipping a default; without it, nothing renders at all. Set to
  `otel/opentelemetry-collector-contrib` (the plain `otel/opentelemetry-collector`
  "core" image doesn't include the `loki` exporter this config uses).
- `addons/redpanda` — three independent, stacked issues, all now fixed:
  1. `resources.memory.container.min` (`750Mi` → `1400Mi`): the chart
     allocates `redpanda = 0.8 × container` plus a near-fixed ~202Mi
     reserve, **and** the redpanda binary itself hard-refuses to start
     below 1024Mi of its own allocation. `container` must clear ~1280Mi
     for the 80% share to exceed that floor.
  2. `startupProbe`/`livenessProbe` exec commands curl an admin-API
     hostname with a trailing dot, which reliably fails to resolve
     (confirmed: `curl` exit 6, ~9.8s) even though the identical name
     without the dot resolves instantly — an internal chart
     inconsistency (the postStart/preStop hooks build the *same* URL
     *without* the trailing dot and work fine). No values path exists to
     fix the probe commands, so `fix-probes.sh` (new file, this unit's
     directory) replaces them via Helm's `postrender` hook with a plain
     `curl localhost:9644` check instead.
  3. `redpanda-console`'s admin URL has the *same* trailing-dot bug, fixed
     via `helm_values.console.console.config.redpanda.adminApi.urls`
     (note the double-nested `console.console` — "console" is a subchart
     whose own values schema also has a top-level `console` key; confirmed
     directly in the subchart's template source). This fix is what
     surfaced the separate CoreDNS/ndots issue above (the dot-less URL
     this override uses is the *bare Service name*, which is the thing
     that isn't resolving).
- `system_node_group` — resized `t4g.medium` → `t4g.xlarge` (Karpenter
  itself couldn't reliably start on the smaller instance — zero log
  output, both liveness/readiness probes timing out, consistent with CPU
  starvation on an already-dense node).

**In `hegarty/terraform` (shared modules) — real bugs, not just config:**
- `eks/access_entries/users/main.tf`, `eks/access_entries/nodes/main.tf` —
  missing `depends_on`/conditional logic (see above).
- `eks/addons/aws/variables.tf` — `service_role_arn` had no default,
  forcing every caller to provide an IAM role even for add-ons
  (`eks-pod-identity-agent`) that genuinely need none. Made optional.
- `eks/addons/helm/main.tf` — `postrender_enabled`/`postrender_binary_path`/
  `postrender_args` were declared as input variables but **never actually
  wired into the `helm_release` resource** — completely dead code until
  this session added the `dynamic "postrender"` block.
- `eks/node_group/main.tf` — `node_group_name` was a fixed string with no
  `lifecycle { create_before_destroy = true }`. Changing `instance_types`
  therefore forced a destroy-then-create replacement — on a
  single-node-only cluster, a real (if brief) total outage. Fixed: switched
  to `node_group_name_prefix` (required for the overlap window) +
  `create_before_destroy = true`.
- `eks/addons/helm/main.tf` provider blocks — both `provider "kubernetes"`
  and `provider "helm" { kubernetes { ... } }` used a static
  `token = data.aws_eks_cluster_auth.this.token`, frozen into the plan at
  read time. EKS auth tokens are valid 15 minutes; any `helm_release` that
  runs longer than that (several did, chasing the redpanda bugs above) can
  have its token expire *mid-apply*, failing with "the server has asked for
  the client to provide credentials" — nothing to do with the chart itself.
  Fixed: replaced with an `exec` block (`aws eks get-token`), which
  regenerates a fresh token on every actual API call instead of reusing one
  frozen at plan time. This was a real, reproduced failure, not a
  theoretical risk — hit it directly on a `redpanda` apply that ran ~16
  minutes end to end.
- `eks/cluster/{main,variables,outputs}.tf` — added a
  `cluster_security_group_tags` input (default `{}`) and an `aws_ec2_tag`
  resource tagging `aws_eks_cluster.this.vpc_config[0].cluster_security_group_id`,
  plus a new `cluster_security_group_id` output. Not a bug fix in the usual
  sense — net-new capability needed to resolve the Karpenter/security-group
  mismatch described under "Resolved" above. `eks-prod`'s
  `us-east-1/eks/cluster/terragrunt.hcl` now sets
  `cluster_security_group_tags = { "karpenter.sh/discovery" = "eks-prod" }`.
- Untracked `metrics/` directory exists in this repo (`grafana/`,
  `prometheus/` module stubs) — **not created by this session**, origin
  unknown, left untouched.

**In `eks-lifecycle` itself**: see that repo's own `SESSION.md` — the
`determineResumePoint` bug (trusted S3 object *existence* instead of a real
plan result) is the single most consequential finding of this whole
session, since it's what caused several "fixed the bug but resume skipped
retrying it anyway" false starts before it was found and fixed.

## Logs & Events pipeline (closed 2026-11-28; was a known gap)

**Now live** — container logs and Kubernetes Events go to BOTH Loki (fast,
72h, dies with the cluster) and CloudWatch (durable, 30d, retained across
`eks-lifecycle down`). Full Ops/DevEx write-up is in the eks-prod PR that
landed it; the short version:
- `addons/otel_agent` — NEW DaemonSet (`otel-agent`), tails
  `/var/log/pods/*` on every node (checkpoints in hostPath
  `/var/lib/otelcol`), adds k8s metadata, derives `service.name` from the
  owning workload → Loki (OTLP) + CloudWatch `/aws/eks/eks-prod/containers`
  (one stream per node — the exporter can't route per pod).
- `addons/otel_collector` — now also watches Events (`k8sobjects`, preset
  `kubernetesEvents`; strips `managedFields`) → Loki
  (`{service_name="k8s-events"}`) + CloudWatch `/aws/eks/eks-prod/events`.
  **Must stay at 1 replica** (a second would duplicate every event). App
  OTLP logs moved to pipeline `logs/otlp`; `loki` exporter replaced by
  `otlphttp` → Loki's native `/otlp`.
- `addons/loki` — compactor retention enabled. `retention_period: 72h` was
  never enforced before (nothing was ever deleted).
- `logging/cloudwatch_log_groups` (module `cloudwatch/log_groups`) +
  `logging/pod_identity/{otel_agent,otel_collector}` — write-only IAM per
  log group. Log groups are `foundation`/`retain` in eks-lifecycle.
- Gotchas: `${env:X}` in collector config must be written `$$${env:X}` in
  terragrunt.hcl; the chart's presets attach to the pipeline named exactly
  `logs`; validate a rendered config with
  `otelcol-contrib validate --config="yaml:<json>"` inside a running
  collector pod (stand in values for env vars/hostPaths it lacks).
- Known limits: events are watched from "now" — anything while the
  collector is down isn't backfilled (API keeps ~1h; not replayed). Agent
  reads new lines only (`start_at: end`) on first start; checkpoints make
  restarts gap-free after that.

### Original gap description (kept for context)

Neither was shipped into Loki (or anywhere else). Found while trying
to retroactively review logs from nodes Karpenter had already cycled out
during this session's investigation — they're genuinely gone, not just
hard to find.

- **Container logs**: `kubectl logs` reads ephemeral, node-local files via
  the kubelet API — nothing ships them anywhere durable. Loki is purely a
  storage/query backend; something else has to actively collect and push
  to it. The OTel Collector (`addons/otel_collector`) is deployed and *is*
  already on the `contrib` image (chosen for its `loki` exporter), but its
  only receiver is `otlp` — it only forwards logs an application explicitly
  pushes to it. Nothing deployed today does that. Closing this needs a
  `filelog` receiver reading node-local container log files, which in turn
  needs the collector running as a `DaemonSet` with host log directories
  mounted — a real shape change from its current single-replica
  `Deployment` mode, not just a config tweak.
- **Kubernetes Events** (e.g. the `DisruptionLaunching: Drifted` Events
  that were the actual proof behind this session's Karpenter/SG
  investigation): a completely separate mechanism from container logs —
  Events live only in the Kubernetes API/etcd, default ~1hr retention,
  never written to any file at all. Needs its own purpose-built watcher —
  the OTel Collector Contrib's `k8sobjects` receiver, or a dedicated tool
  like `kubernetes-event-exporter` — feeding the same already-wired
  `logs → loki` pipeline.

Both are now implemented exactly along these lines (see above).

## Commit/PR history — everything from this session is now merged

All of it landed as separate, scoped PRs (reviewed and merged 2026-11-27-28),
not one giant commit — each one independently reviewable, matching how
these bugs were actually found and fixed one at a time:
- `hegarty/eks-prod`: #8 (`access_entries` dependency ordering), #9
  (Karpenter CRD chart/OCI path/AMI selector), #10 (`eks-pod-identity-agent`
  + `aws-ebs-csi-driver`), #11 (node group resize), #12 (cluster SG
  tagging), #13 (observability + messaging addon fixes).
- `hegarty/terraform`: #13 (`access_entries` module fixes), #14
  (`service_role_arn` optional), #15 (`node_group` `create_before_destroy`),
  #16 (`cluster_security_group_tags`), #17 (`helm` module `postrender` +
  `exec`-based auth).
- `hegarty/eks-lifecycle`: two plain commits (no remote, no PR flow) — the
  `resume.go` fix/tests, and the ADR update recording the Redpanda
  data-durability gap.

2026-11-28 follow-up work, same pattern:
- `hegarty/eks-prod`: #14 (SESSION.md resume notes), #15 (Karpenter
  ServiceMonitor + dashboard), #16 (Redpanda on-demand + do-not-disrupt),
  #17 (spot service-linked role unit + `root.hcl` fallback fix), #18
  (NodePool Cilium `startupTaints`).
- `hegarty/terraform`: #18 (`baseline/service_linked_roles`), tagged
  `baseline/service_linked_roles/v1.0.0` via `make release`.
- `hegarty/eks-lifecycle`: `1867cdc` (retain the account unit on `down`)
  plus an `ADR.md` note recording the disposable-by-default trap.
- `hegarty/shop_docs`: ADR-0005 update (Redpanda placement).

`main` requires a passing `trufflehog` check, signed commits, and
up-to-date branches in both GitHub repos: wait for the scan before
merging, and `gh pr update-branch` the second of two sibling PRs.

Every cross-repo pair (the three above that touch both `eks-prod` and
`hegarty/terraform`) merged `hegarty/terraform`'s half first, matching
consumption order — though `$MODULE_SOURCE` makes this moot for local
iteration, it matters for anyone doing a clean checkout later.

## Update 2026-12-31 — shop_advertising units (#55, applied)

shop_docs ADR-0022 (Google Ads MVP). Applied from the PR branch on 2026-12-31 at the
owner's request (SSO `org-admin`, exported credentials); all four units re-plan clean.
- `secrets/google_ads_devmoto`: `commerce-intel/google-ads/devmoto`, created by hand with the
  `devmoto-ads-mvp` JSON key on 2026-12-30, **imported**
  (`terragrunt import aws_secretsmanager_secret.this commerce-intel/google-ads/devmoto`).
  The apply only set the description; default KMS key, one version, value not read.
- `ecr/shop-advertising`: `commerce-intel/shop-advertising`, the same 3 rules as `shop-ingestor`.
  The first re-plan showed only an outputs diff (`tags` `null` -> `{}`). A `-refresh-only`
  apply saved it.
- `github_push/shop_advertising`: `github-shop-advertising-ecr-push`, sub
  `repo:hegarty@1572067/shop_advertising@1518742648:ref:refs/heads/main`, push to its own
  repo only. Planning it needs ECR applied first (dependency outputs). shop_advertising has
  no rulesets until GitHub Pro, so any push to its `main` can use the role.
- `pod_identity/advertising`: `eks-prod-shop-advertising` for SA `shop-advertising` in
  `commerce-intel` (association `a-gjpzmtaebl6ibh8dy`). Its only permission is
  `GetSecretValue` on the Google Ads secret. `simulate-principal-policy`: allowed on that secret,
  implicitDeny on the ingestor's secret. The DB secret gets added at M2.
- **Retained** in eks-lifecycle #33, all four. **The Pod Identity role is the first retained
  `pod_identity` unit** (owner decision 2026-12-30). After the next `down`/`up`, check that the
  association was recreated (`aws eks list-pod-identity-associations --cluster-name eks-prod
  --namespace commerce-intel`).
- To do: once the first image is in ECR, add `ecr/shop-advertising` to
  `gitops/github/ecr_check` and `ecr_promote`, in a separate PR.

## Update 2026-12-29 — shop_ingestor release: push role, promoted-image rule (#53, applied)

Applied from the PR branch on 2026-12-29 at the owner's request, then merged (`6a8dac1`).
All four units re-plan clean; the role's trust condition and the three lifecycle rules
were checked live. The first release (`v20261229-34b2771d8e5f`) pushed with the role, and
shop_ingestor's reconciler now runs from eks-prod-gitops#41 (backfill: 3,778 orders).
- New unit `workloads/commerce-intel/github_push/shop_ingestor`: role
  `github-shop-ingestor-ecr-push`, trusted only for `hegarty/shop_ingestor` `main` (immutable
  subject, repo ID 1372237653), push to `commerce-intel/shop-ingestor` only. Used by
  shop_ingestor#45's `release` job. Plan: 2 to add. Retained in eks-lifecycle like the
  portfolio's push role.
- `ecr/shop-ingestor`: lifecycle rule 1 keeps `promoted-*` images, as
  `shop-product-portfolio`'s. Plan: the lifecycle policy resource is replaced (1 add,
  1 destroy); the repository is untouched.
- `gitops/github/ecr_check` and `ecr_promote`: the ingestor repo added, so eks-prod-gitops
  can check and protect its pinned digest. Plan: 1 change each.

## Update 2026-12-28 — shop_ingestor's own Shopify app secret (#52, applied)

Applied by hand from the PR branch on 2026-12-28, at the owner's request:
- New unit `workloads/commerce-intel/secrets/shopify_devmoto_ingestor`
  (`commerce-intel/shopify/devmoto/ingestor`, JSON `client_id`/`client_secret`, shop_docs
  ADR-0021). The owner created the secret with its value first, so it was **imported**
  (`terragrunt import aws_secretsmanager_secret.this commerce-intel/shopify/devmoto/ingestor`).
  The apply only set the description and provider defaults; the value was not read or
  changed. Retained like the other secret units.
- `pod_identity/ingestor`: the `eks-prod-shop-ingestor` role now reads that secret
  instead of `commerce-intel/shopify/devmoto` (plus the DB credentials and the raw-archive
  write, unchanged). Live policy checked after apply.
- Both units plan clean afterwards. The old `secrets/shopify_devmoto` unit is no longer
  read by anything; remove it once the ingestor is verified.
- Still needed for the ingestor: a `github_push/shop-ingestor` role and its CI release job.

## Update 2026-12-06 — Product Portfolio units and GitHub OIDC

Merged to `main`, **not yet applied** (next `eks-lifecycle up`):
- `us-east-1/account/github_oidc` (#32): the account's GitHub Actions OIDC provider,
  module `github_oidc/provider` v1.0.0 (`prevent_destroy`). Account-wide, next to
  `service_linked_roles`. Plan: 1 to add. No provider existed before. Per-app push roles
  (module `github_oidc/role`, exact subjects only) will go in
  `workloads/commerce-intel/github_push/<app>`.
- `workloads/commerce-intel/` (#30): `ecr/shop-product-portfolio`,
  `secrets/shopify_devmoto_portfolio`, `secrets/product_portfolio_operators`,
  `pod_identity/product_portfolio` (GetSecretValue on the DB + those two secrets only).
- **Both portfolio secrets were created by hand (with values) on 2026-12-06 and imported**
  into their units' state the same day (#31 records the command). Plan afterwards: in-place
  description update only — values untouched. If a unit's secret already exists and
  isn't in state, `up` fails with "already exists"; import, don't delete.
- All of the above except the Pod Identity role are retained across `down`
  (eks-lifecycle #12, #14).
- Live check 2026-12-06: cluster ACTIVE; RDS `commerce-intel` available (PG 16.13);
  `commerce-intel/shop-{ingestor,analytics,notifier}` ECR repos exist and are empty.

### 2026-12-07
- The pipeline `up` started 15:35 failed at `account/github_oidc`: the platform role's
  `NoIdentityPlaneChanges` guardrail denies `iam:CreateOpenIDConnectProvider` (by
  design). That unit is now documented as **human-applied once** (`terragrunt apply`
  with SSO admin creds); after that the pipeline plans it as "No changes". The run
  aborted early (VPC/budgets-level foundation steps only; no cluster created).
- The 12-06 21:20 pipeline `down` tried to delete both Product Portfolio secrets: it ran
  a runner image built before the retain entries merged. The guardrail blocked the
  deletes; both secrets are intact. After any `eks-lifecycle` `lifecycle.yaml` change,
  rebuild the runner image before the next pipeline run.
- Added `workloads/commerce-intel/github_push/shop_product_portfolio` (module
  `github_oidc/role` v1.0.0): trust = `repo:hegarty/shop_product_portfolio:ref:refs/heads/main`
  only; may push to its own ECR repository only. Plans once the provider and ECR repo exist.
- Provider applied by hand (SSO admin); the 22:55 `up` planned it as "No changes" and
  created the push role (#35 merged 3 s before PlatformUp fetched `main`).
- That run's VerifyUp failed once: an otel-agent DaemonSet pod was bound to a node
  Karpenter then removed; a retry 20 minutes later passed. eks-lifecycle now waits for
  readiness with a deadline instead of checking once.
- **The read-only role can't read Flux objects.** Probed as the real
  `eks-lifecycle-readonly` identity (a one-off build of `eks-lifecycle-verify-up`):
  Deployments `list=yes`, Kustomizations/GitRepositories/FluxInstances `list=no`.
  `AmazonEKSViewPolicy` covers built-in kinds only. (`kubectl auth can-i --as` doesn't
  test this: access policies apply to the real IAM identity, not an impersonated name.)
  Fix: the access entry puts the role in group `eks-lifecycle:flux-view`, and
  `eks/rbac/flux_view` (module `eks/rbac/cluster_read_only` v1.0.0) binds that group to
  get/list/watch on Flux's kinds only. Needs terraform tags `eks/rbac/cluster_read_only/v1.0.0`
  and `eks/access_entries/users/v1.1.0` (terraform#28) before this merges.
- 2026-12-08: the first `shop_product_portfolio` release run was refused
  (`Not authorized to perform sts:AssumeRoleWithWebIdentity`). The repo uses GitHub's
  **immutable subject** (`use_immutable_subject: true`), so the token's sub is
  `repo:hegarty@1572067/shop_product_portfolio@1485946124:ref:refs/heads/main`. The push
  role now trusts that (module `github_oidc/role` v1.1.0). For any new push role, read the
  repo's format first: `gh api repos/OWNER/REPO/actions/oidc/customization/sub`.

## Update 2026-12-13/15 — ephemeral edge, faster lifecycle, source allow-list

- **Ephemeral edge (2026-12-13):**
  - `identity/edge` (ALB + WAF) and `identity/dns` are disposable. `dns` writes the four
    alias A records in the management account's `devmoto.us` zone through role
    `eks-prod-devmoto-edge-records` (landingzone; limited to those four names).
  - The 4 hand-added hostname CNAMEs were deleted. The ACM validation CNAMEs and the
    SES records stay.
  - `deletion_protection = false` on the ALB.
- **Teardown fixes:** the Karpenter NodePool `terminationGracePeriod: 10m` (#42) bounds
  drains that a PDB would otherwise block. `otel_agent` runs as `system-node-critical`
  (#40).
- **Production (2026-12-14):**
  - Keycloak prod and the app's OIDC sign-in are live (`eks-prod-gitops` #12).
  - `session_key` in `commerce-intel/product-portfolio/devmoto-operators` was rotated,
    because the old value wasn't valid base64 and the OIDC pod crash-looped.
  - Lesson: when deleting a pod, name it. A label selector also deleted the healthy
    pod, causing a few seconds of downtime.
- **Source allow-list (#43, merged 2026-12-14; module `edge/public_alb/v1.1.0`):**
  - The WAF returns 403 to every source except SSM `/eks-prod/edge/allowed-sources`
    plus the NAT gateways' current IPs. `identity/edge` now has `dependency "nat"`.
  - Manage it with `scripts/edge/allowed-sources.sh show|set|add|remove`. It refuses an
    empty list and anything wider than /8, and it updates the live IP set when the edge
    exists.
  - Plan against the live edge (2026-12-14): 1 to add (IP set), 1 to change (web ACL),
    0 to destroy. It wasn't applied by hand; the next `up` creates the edge with it.
- **State:** the owner ran `eks-lifecycle down` on the night of 2026-12-14 (reported by
  the owner; not re-checked here because the SSO session had expired).
- **Next `up`:**
  - check 200 from the owner's address and 403 from elsewhere, and that app sign-in
    (through the NAT) works;
  - compare stage times with the 2026-12-14 run `05df7dfc` (39 min, about the same as
    before the provider mirror and parallelism 16).

## Update 2026-12-12 — DevMoto identity (Keycloak), shop_docs ADR-0019

New: `us-east-1/workloads/identity/*`, `eks/addons/aws_load_balancer_controller/{role,addon}`
(TargetGroupBinding only), `eks/ingress/alb_to_nodes`, `scripts/keycloak/*`, and a
`commerce-intel/pod_identity/product_portfolio` change (reads the prod `devmoto-app`
client secret). Retain rules: eks-lifecycle #19 (merged first; unlisted units are
disposable).

- **Applied by hand on 2026-12-12** (SSO admin, `MODULE_SOURCE` from the then-unmerged
  modules; re-planned against the v1.0.0 tags afterwards: "No changes" for all three):
  - `identity/certificate`: ACM cert for auth./app./auth.staging./app.staging.devmoto.us, ISSUED.
  - `identity/edge`: ALB `devmoto-edge` (`devmoto-edge-865830531.us-east-1.elb.amazonaws.com`),
    target groups `kc-prod`, `app-prod`, `kc-staging`, `app-staging`, WAF `devmoto-edge-paths`.
  - `identity/ses`: identity `auth.devmoto.us` and the sender users
    `ses-smtp-keycloak-{prod,staging}`. The pipeline's `NoIdentityPlaneChanges` guardrail
    denies `iam:CreateUser` / `PutUserPolicy`, so those users had to be created by hand.
    Changing them later also needs SSO admin.
- **DNS is in the management account's `devmoto.us` zone, added by hand** (no delegation;
  the owner's choice): 4 ACM validation CNAMEs (keep them; renewal uses them),
  4 hostname CNAMEs to the ALB, and SES DKIM / MAIL FROM records (unit outputs
  `validation_records` / `dns_records`).
- Two module bugs found by the apply: SG descriptions can't contain `>`, and ALB path
  patterns can't contain `%` or `;`. Encoded traversal (`/realms/devmoto/%2e%2e/master`)
  is now refused by WAF on the Keycloak hosts. Live probes all 404 with "Not Found".
- Not applied yet (next `up`): secrets shells, ECR, Pod Identity roles, GitHub roles
  (`shop_keycloak` repo ID 1494256301, immutable subject), the load balancer controller,
  `alb_to_nodes`. SES is still in the sandbox.

## Next steps

1. ~~Re-run `eks-lifecycle resume`~~ — done 2026-11-27. ~~Verify
   Karpenter provisions~~ — done 2026-11-28, on spot (see above). Next:
   the application layer (`ROADMAP.md` item 6 —
   `shop_ingestor`/`shop_analytics`/`shop_notifier` have no charts yet).
2. ~~Close the container-log/Kubernetes-Events gap~~ — done 2026-11-28
   (Loki + CloudWatch). Follow-ups: Grafana dashboards/alerts on top of it
   (e.g. alert on `Warning` events, OOMKilled, BackOff), and once apps exist,
   have them emit JSON logs so `| json` / Insights fields work without
   regexes.
3. ~~Module tags~~ — **fixed 2026-11-28; a clean checkout now works.**
   Was: 17 referenced tags missing, and `eks/cluster`/`eks/node_group`
   `v1.0.0` stale (predating `cluster_security_group_tags` /
   `create_before_destroy`). Done: `terraform fmt` on 3 modules that
   blocked `make release` (terraform#19), tagged the 17 at `v1.0.0`, cut
   `eks/cluster/v1.1.0` + `eks/node_group/v1.1.0` and bumped
   `us-east-1/eks/{cluster,system_node_group}` to them. Proof: planned all
   40 units with `$MODULE_SOURCE` **unset** (every module fetched from
   GitHub by tag) — every result identical to planning against the local
   source. **Keep it that way**: tag a module (`make release`) before the
   eks-prod change consuming it merges. When verifying, don't run plans in
   parallel — concurrent runs race on shared dependencies' caches
   ("plugins not installed" / truncated state); serial runs are clean.

   Three pre-existing plan diffs surfaced, identical with local or tagged
   source (so not tag-related), each worth a small module fix later:
   - `system_node_group`: perpetual `launch_template.version "1" ->
     "$Latest"` (config says `$Latest`, AWS stores the resolved number) —
     pin `latest_version` from the launch template resource instead.
   - `workloads/commerce-intel/ecr/*`: output-only `tags = null -> {}`.
   - `eks/cluster`: output-only `cluster_auth` (a fresh token every plan,
     expected).
4. Once things are stable, decide whether to actually push `eks-lifecycle`
   to GitHub — it's been real-world validated now, not just locally built.
