# Renaming compliant-dev to se-dev

Scope: the compliant-dev hub (`compliant-dev-infra`), `compliant-dev-workload0`
and `andalusia`. Nothing else. This builds se-dev, not prod.

Revised 2026-12-21. First written 2026-12-10; what changed since is in
[What changed](#what-changed-since-2026-12-10).

The naming and DNS layout is set by the ADR in CCI-MOC/ops-docs#71
("Standardizing domain resource records for OpenShift clusters"), still open at
head `86b6eef`, and by the key convention it is meant to carry: a cluster's key
is `<cluster>-<environment>`. The ADR text does not say that yet. "se" stands
for secure enclave. Every name is in [SE-DEV-NAMES.md](SE-DEV-NAMES.md).

## What this is for

The rename needs a rebuild, because a cluster's name and base domain are fixed
at install. A rebuild is also the first real run of the build automation, which
cannot be run without a cluster to build. So the plan is built to do both, and
to write down every step that needed a hand.

A rehearsal under the current names can run first and does not wait on any of
the decisions below: [HUB-REBUILD-REHEARSAL.md](HUB-REBUILD-REHEARSAL.md). This
rename is then a second rebuild, on automation that has already run once.

## What changed since 2026-12-10

- **Delegation is settled** (old question 5). moc-dns is retired: moc-aws #104
  (merged 2026-12-11) imported its records and creates NS delegation itself
  from each hosted zone's `parent`. se-dev's zones are three entries in
  moc-aws `hosted-zones.tf`, not static NS records in moc-dns.
- **The ADR has not moved.** Head is still `86b6eef`. IS&T approval is unlikely
  before January, and it is a future-looking decision, not current practice.
  Two objections in its thread bear on the installed hub name (question 8).
- **The ignition name** (old question 2): the hosted-cluster chart renders
  `ignition-<cluster>.<hcp-int domain>`. The `*.hcp-int.hub...` wildcard covers
  it, so no record per cluster.
- **The hardware changed.** The hub's workers are three Lenovo SD530s, not
  FC430s (oac-apps #337, oac-infra #56). The FC430s are out of this plan.
- **The automation exists.** `BUILD-WITH-AUTOMATION.md` and `BUILD-CHECKLIST.md`
  (oac-infra #74 to #76) replace "following HUB-AND-CLUSTER-RUNBOOK". Several
  steps have never run for real; this rebuild is their first run.
- **The oac-apps footprint grew:** 85 files and 202 references to
  `compliant-dev` on main (74 and 185 on 2026-12-10), plus 20 in the compliance
  tests and accepted lists (oac-apps #461), 6 files in oac-infra, 5 in
  moc-aws and 2 in moc-keycloak.
- **Stateful data on the hub is better known** (table below).
- **Sanitization of reused nodes** is now a step (A2), with an interim method
  that is not an official decision (MOC-issues #863).

## Roles, so the names survive the rename

| Role | Today | After |
| --- | --- | --- |
| Hub cluster | `compliant-dev-infra` | installed as `hub`; repo directory and secrets `hub-se-dev` |
| Hypervisor cluster (also a hosted cluster) | `compliant-dev-workload0` | `workload0`, key `workload0-se-dev` |
| Hosted cluster | `andalusia` | `andalusia`, key `andalusia-se-dev` |

The environment is `se-dev`; its base domain is `se-dev.massopen.cloud`.

## Hardware

From oac-infra's `infra/inventory/00hosts.yaml` and the live clusters.

| Cluster | Nodes |
| --- | --- |
| Hub | 3 Dell R440 masters (MOC-R440-U14 to U16, iDRAC) and 3 Lenovo SD530 workers (MOC-R4PCC06U03-N02 to N04, XCC). Not FC430s |
| workload0 | 2 Lenovo SD665-N V3 with H100s (MOC-R4PCC02U15, U16) and 2 SD530 compute nodes (MOC-R4PCC06U11-N01, U13-N01) |
| andalusia | KubeVirt VMs on workload0 |

The boot media, the three node lists and the wipe step all follow this
hardware. The hub's masters and workers use different BMC types (`idrac`,
`lenovo`).

## Target records

Hub, base domain `hub.se-dev.massopen.cloud`:

| Record | Today |
| --- | --- |
| `api.hub.se-dev.massopen.cloud` | `api.compliant-dev-infra.nist.int.massopen.cloud` |
| `api-int.hub.se-dev.massopen.cloud` | `api-int.compliant-dev-infra.nist.int...` |
| `*.apps.hub.se-dev.massopen.cloud` | `*.apps.compliant-dev-infra.nist.int...` |
| `s3.hub.se-dev.massopen.cloud` | `s3.compliant-dev-infra.nist.int...` (a ClusterIP, resolves only in-cluster) |
| `*.hcp.hub.se-dev.massopen.cloud` | zone `hcp.nist.int.massopen.cloud` |
| `*.hcp-int.hub.se-dev.massopen.cloud` | zone `hcp-int.nist.int.massopen.cloud` |

Each hosted cluster, domain `<cluster>.se-dev.massopen.cloud`:

| Record | Today (workload0) |
| --- | --- |
| `api.<cluster>.se-dev.massopen.cloud` | `api-external-compliant-dev-workload0.hcp-int.nist.int...` |
| `api-int.<cluster>.se-dev.massopen.cloud` | `api-internal-compliant-dev-workload0.hcp-int.nist.int...` |
| `*.apps.<cluster>.se-dev.massopen.cloud` | `*.apps.compliant-dev-workload0.hcp.nist.int...` |
| `s3.<cluster>.se-dev.massopen.cloud` | `s3.compliant-dev-workload0.hcp.nist.int...` |

The hub resolves, through its HCP wildcards, `oauth-<cluster>`,
`konnectivity-<cluster>` and `ignition-<cluster>` under `hcp.hub.se-dev...`
and `hcp-int.hub.se-dev...`. A hosted cluster's kubeconfig still points at
HyperShift's own `api-internal-<cluster>.hcp-int.hub...` name.

There are three zones per environment, as today (`nist.int`, `hcp.nist.int`,
`hcp-int.nist.int`): `se-dev.massopen.cloud`, `hcp.hub.se-dev.massopen.cloud`
and `hcp-int.hub.se-dev.massopen.cloud`. The environment zone is OpenTofu in
moc-aws; the two `hcp` zones are external-dns's, delegated from it.

## Questions

| # | Question | Status |
| --- | --- | --- |
| 1 | Hub `api-int` | Closed: `api-int.hub.se-dev.massopen.cloud` |
| 2 | ignition-server name | Closed: the chart renders `ignition-<cluster>`; the wildcard covers it |
| 3 | S3 endpoint | Closed: `s3.hub.<env>` and `s3.<cluster>.<env>`, records in the environment zone |
| 4 | Who owns hosted-cluster records | Closed as this plan reads it: environment zone is OpenTofu, the two `hcp` zones are external-dns. The ADR still says mechanisms cannot be mixed; it should say this |
| 5 | Delegation | **Closed.** moc-aws creates it from `hosted-zones.tf`; moc-dns is retired |
| 6 | Key convention | Decided in the thread 2026-12-15 (`<cluster>-<environment>`; cluster and DNS name bare). **Not in the ADR text yet** |
| 7 | The ADR's examples | Open: they show `workload0.se` and `workload0-staging.se` and should state the key convention |
| 8 | Same bare name in every environment | **Open, and it can change the installed hub name.** schwesig: `workload0` in every environment reads the same in ACM, Slack alerts, billing and Keycloak client IDs, and renaming a cluster splits its history. atyronesmith asked whether the cluster name should stay unique. Neither has an answer in the thread |
| 9 | What to carry from the old hub | Open (below) |
| 10 | Wipe for reused nodes | Open: interim Clear, not an official decision (MOC-issues #863); where the record lives is open (#942, #943) |

## Gates before the hub is built

The hub is what makes this expensive, and only two things about it are fixed
at install: its **cluster name** and its **base domain**. Everything else (the
Secrets Manager path, the oac-apps directory, IAM roles, Keycloak client IDs)
is configuration that can be renamed without a rebuild, though not cheaply.
So the gates are about those two:

1. **The installed cluster name.** `hub` (the ADR) or something carrying the
   environment (question 8). Get it answered for the hub only.
2. **The base domain** `hub.se-dev.massopen.cloud`. With delegation in moc-aws
   this is in our hands: add the three zones. It only moves if gate 1 does.
3. **Phases 1 to 4 merged** (below), so the rebuild runs from `main`.
4. **The open PRs landed:** oac-apps #459 to #467 and #470, and oac-infra #73
   to #76. The rename PR touches 85 files, and the automation should run from
   `CCI-MOC/main`, not a fork branch. compliant-dev-infra's `bootstrap` is
   hand-pointed at a branch today, and a rebuild would not reproduce that.
5. **A hand-change sweep** of all three clusters (`--show-managed-fields`), so
   anything set by hand is in git before the cluster that holds it is gone.
6. **An explicit go-ahead** for the teardown.

## Phases

0. **Decisions.** Gates 1 and 2; then questions 6 to 8 as far as they affect
   names.
1. **moc-aws.** Three zones in `hosted-zones.tf` (delegation is automatic); the
   hub's records and the `s3` record; the hub's and the hosted clusters'
   cert-manager and external-dns policies, IAM users and OIDC roles
   (`cert-manager-policies.tf`, `external-dns-policies.tf`, `iam-users.tf`).
   Its own reviewers approve.
2. **moc-keycloak.** New redirect URIs and client IDs for the OpenShift OIDC
   client and the Quay client (`client_quay.tf`, `main.tf`).
3. **Secrets Manager.** Three families: `cluster/compliant-dev-infra/*` to
   `cluster/hub-se-dev/*`, including `etcd-backup-volume`; each hosted
   cluster's own (portworx, pure-cosi, nfs-tls-ca and the like) to
   `cluster/<cluster>-se-dev/*`; and the hub's copies of a hosted cluster's
   access (`.../hostedcluster/<cluster>/*`). The `remoteKey`s in oac-apps values
   and the ExternalSecrets change with them. The FlashBlade realms are new
   (`hub-se-dev` and so on; naved001, everpure-moc).
4. **oac-apps and oac-infra, merged before the rebuild.** In oac-apps:
   `values/compliant-dev-infra` to `values/hub-se-dev` and its hosted-cluster
   directories; `hosted-clusters/compliant-dev-infra`; the applicationset test
   fixtures; the charts that hardcode names (etcd-backup, pure-cosi,
   user-projects, platform-hardening, quay, portworx, openshift-gitops,
   object-storage-proxy, hosted-cluster); `scripts/check_alert_routing.py`; and
   in #461 the accepted lists, `verify.sh` (20 references) and the baseline
   file names. In oac-infra: `hub-images/group_vars`, the inventory, the
   boot-media names and the docs.
5. **Rebuild.** See below.
6. **Afterwards.** The harness inventory and `clusters/*.yml`, local kubeconfig
   names (`~/kubeadmin-hub-se-dev` and so on), ACS cluster names, the IS&T deck
   and the cluster diagram.

## The rebuild

Two stages, so a later change to a hosted cluster's name costs less than a hub:

**Stage 1, the hub.** It is installed once, under names that are final (the
gates). Everything hosted lives on it, so this takes workload0 and andalusia
down with it; they are rebuilt in stage 2, not carried over.

**Stage 2, hosted clusters,** in order: workload0 (its workers re-provisioned as
agents), then andalusia (VMs on workload0). If a hosted name changes after
this, only this stage repeats, workload0 first, because andalusia runs on it.

Follow `BUILD-WITH-AUTOMATION.md`: the hub is steps A1 to A14, workload0 is
B1 to B8, andalusia is D1 to D8. Keep a plain log of every step that needed a
hand, and feed it back into the runbook, the step docs and RUNBOOK-AUTOMATION.md.

**What the rebuild proves for the first time:** `setup-acs.sh` (A11, B7) and the
ACS registration secret (#830); `update-agents.yaml` (B5, only `--check` so
far); `render-lvms-disk-mc.py --apply` (C3); the USBGuard result of A4.

**Wipe (A2).** Every node being reused is wiped with a record. The BMC types
differ (the hub's masters are iDRAC, its workers and the GPU nodes XCC), and
hardware RAID is turned off first. The method is the interim Clear from oac-infra
#68. Where the records are kept is unsettled.

### What the old hub holds

| Data | Today | After the rebuild |
| --- | --- | --- |
| Hosted clusters' etcd | `lvms-vg0`, `Delete` | Gone; restored from the per-cluster etcd backups only if wanted |
| etcd backups (hub, workload0, andalusia) | FlashBlade, `Retain` | Stay on the old realm, not mounted |
| Compliance scan results | `Retain` PVs, `compliance-results` bucket | Stay on the old realm; keep as evidence |
| ACS Central database | `Delete` | Gone; the new Central starts empty |
| Quay: Postgres, Clair, and the `moc-quay` bucket | `Delete` PVs, bucket on the old realm | Gone unless copied; images must be pushed again |
| Loki and its `logging-loki` bucket | `Delete` PVs | Gone; audit history starts again |
| ACM observability (Thanos, `acm-observability` bucket) | `Delete` PVs | Metrics history starts again |
| Prometheus, Tekton results | `Delete` | Gone |
| Tang server | outside the clusters | Survives (`tang.massopen.cloud`) |

New realms mean the old data stays where it is and is not reachable from the new
clusters. Question 9 is which of it, if any, is copied first. The compliance
evidence is the one item that should not be lost.

**Path A, rebuild** under the new names, as above. **Path B, alias:** keep the
installed names and add the new ones as additional ingress and API names with
cert-manager certificates. It is cheap and reversible, but the installed names
persist internally (secrets, realms and ACS keep the old key), so it is not a
rename.

## Verification after the rebuild

The harness (or `verify.sh`, until the harness has every check) on all three
clusters; forced Compliance Operator rescans compared with the baselines in
oac-apps #461; ACS sensors reporting; Argo CD applications healthy, with the new
hub reaching the spokes through the new ManagedCluster names; the stale-backup
alert evaluating on every cluster; and the performance tests rerun, since the
hardware is reinstalled.

## Permission

The rebuild tears down clusters and needs an explicit go-ahead. Phases 1 to 4 do
not touch a running cluster and can be prepared ahead of it.
