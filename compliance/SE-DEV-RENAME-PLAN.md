# Renaming compliant-dev to se-dev

Scope: the compliant-dev hub (`compliant-dev-infra`), `compliant-dev-workload0`
and `andalusia`. Nothing else.

The naming and DNS layout is set by the ADR in CCI-MOC/ops-docs#71
("Standardizing domain resource records for OpenShift clusters"), still open
at head `86b6eef` (2026-12-09), and by how the `se` (prod) environment was
actually built from it: `se-prod-hub`, `se-core` and `se-staging-workload0`,
read on 2026-12-10 from the clusters, moc-aws main (`1f8e893`) and moc-dns
main. Where the two differ, this plan follows what prod did, because se-dev
should look like it. "se" stands for secure enclave.

This builds se-dev, not prod. Prod is the pattern for names and DNS structure
only: its hardware, hub-and-staging layout, timeline and disk-encryption plans
do not carry over.

## What prod looks like

| | Prod (`se`) |
| --- | --- |
| Environment zone | `se.massopen.cloud`, in moc-aws; delegated by static NS records in moc-dns's `massopen.cloud` zone file |
| Two more zones, delegated from it | `hcp.hub.se.massopen.cloud`, `hcp-int.hub.se.massopen.cloud` (where external-dns and the hub's HCP wildcards write) |
| Hub | installed as `hub`: API `api.hub.se...`, `api-int.hub.se...`, apps `*.apps.hub.se...`; repo directory `se-prod-hub`; Secrets Manager `cluster/se-prod-hub/...` |
| Standalone cluster | installed as `core`: `api.core.se...`, `*.apps.core.se...`; directory and secrets `se-core` |
| Hosted cluster | HostedCluster and ManagedCluster named `se-staging-workload0`, base domain `se.massopen.cloud`, so its domain is `se-staging-workload0.se.massopen.cloud`; directory `values/se-prod-hub/se-staging-workload0`; secrets `cluster/se-prod-hub/hostedcluster/se-staging-workload0/` |

So the cluster's own name becomes its DNS label: the hub and `core` are named
for their role and sit directly under the environment, and a hosted cluster is
named `<environment>-<role>-<name>`.

The ADR's own example, `workload0-staging.se.massopen.cloud`, was tried and
reverted: moc-aws#101 (2026-12-10, "Reverting to old naming convention due to
unintended side-effects") renamed `workload0-staging` to `se-staging-workload0`.
The PR does not say what the side effects were.

## Roles, so the names survive the rename

| Role | Today | After |
| --- | --- | --- |
| Hub cluster | `compliant-dev-infra` | installed as `hub`; repo directory and secrets `hub-se-dev` |
| Hypervisor cluster (also a hosted cluster) | `compliant-dev-workload0` | `workload0`, key `workload0-se-dev` (question 6) |
| Hosted cluster | `andalusia` | `andalusia`, key `andalusia-se-dev` (question 6) |

The environment is `se-dev`; its base domain is `se-dev.massopen.cloud`, as
`se` is for prod. Records in the environment zone are managed through the
OpenTofu configuration in moc-aws. The delegation to it is a set of static
NS records in moc-dns, as for `se`.

## Target records

Hub, base domain `hub.se-dev.massopen.cloud` (every one of these exists for
`hub.se` today, and so does `api-int`):

| Record | Today |
| --- | --- |
| `api.hub.se-dev.massopen.cloud` | `api.compliant-dev-infra.nist.int.massopen.cloud` |
| `api-int.hub.se-dev.massopen.cloud` | `api-int.compliant-dev-infra.nist.int...` |
| `*.apps.hub.se-dev.massopen.cloud` | `*.apps.compliant-dev-infra.nist.int...` |
| `s3.hub.se-dev.massopen.cloud` | `s3.compliant-dev-infra.nist.int...` (ClusterIP, resolves only in-cluster; prod uses `172.30.0.53`) |
| `*.hcp.hub.se-dev.massopen.cloud` | zone `hcp.nist.int.massopen.cloud` |
| `*.hcp-int.hub.se-dev.massopen.cloud` | zone `hcp-int.nist.int.massopen.cloud` |

Each hosted cluster, domain `<cluster>.se-dev.massopen.cloud` (the cluster name
is the label; question 6):

| Record | Today (workload0) |
| --- | --- |
| `api.<cluster>.se-dev.massopen.cloud` | `api-external-compliant-dev-workload0.hcp-int.nist.int...` |
| `api-int.<cluster>.se-dev.massopen.cloud` | `api-internal-compliant-dev-workload0.hcp-int.nist.int...` |
| `*.apps.<cluster>.se-dev.massopen.cloud` | `*.apps.compliant-dev-workload0.hcp.nist.int...` |
| `s3.<cluster>.se-dev.massopen.cloud` | `s3.compliant-dev-workload0.hcp.nist.int...` |

Names the hub resolves for each hosted cluster, through its HCP wildcards:
`oauth-<cluster>`, `konnectivity-<cluster>` and `ignition-<cluster>` (or
`ignition-server.<cluster>`; both resolve) under `hcp.hub.se-dev...` and
`hcp-int.hub.se-dev...`. A hosted cluster's kubeconfig still points at
HyperShift's own `api-internal-<cluster>.hcp-int.hub...` name, as
`se-staging-workload0`'s does, so those wildcards stay in use.

The three zones per environment today (`nist.int`, `hcp.nist.int`,
`hcp-int.nist.int`) become three again, as in prod: `se-dev.massopen.cloud`,
`hcp.hub.se-dev.massopen.cloud` and `hcp-int.hub.se-dev.massopen.cloud`.
They are not one zone.

## Questions, and what prod answers

1. **Hub `api-int`.** Answered by prod: `api-int.hub.se...` exists, pointing at
   the hub's API address. Use `api-int.hub.se-dev.massopen.cloud`.
2. **ignition-server name.** Answered by prod: the `*.hcp-int.hub.se...` wildcard
   resolves every form, so HyperShift's hyphen name works without a record per
   cluster.
3. **S3 endpoint.** Answered by prod: `s3.hub.se...` is a record in the
   environment zone pointing at the in-cluster address; `s3.core.se...` has no
   record.
4. **external-dns.** Answered by prod: it keeps running. It writes into the
   delegated `hcp.hub.se...` zone (moc-aws#102 and #103), while the
   environment zone's records are OpenTofu. The ADR's rule against mixing
   mechanisms holds because each zone has one.
5. **Delegation.** Answered by prod: static NS records in moc-dns's
   `massopen.cloud` zone file (`se.massopen.cloud`, four records). se-dev needs
   the same, a PR to moc-dns with its approvals.
6. **Decided 2026-12-15 (ADR, ops-docs#71): keys are `<cluster>-<environment>`; cluster and DNS names are bare.** Earlier discussion, kept for the reasons: Prod's names are
   `<environment>-<role>-<name>`, where the role (`staging`) is a cluster
   inside the `se` environment. se-dev is the environment itself, so the
   analogue is unclear: plain `workload0` and `andalusia` (the ADR's form, with
   `se-dev` already in the domain), or `se-dev-workload0` and `se-dev-andalusia`
   (prod's form, which puts `se-dev` in the name twice). What were the side
   effects that moc-aws#101 reverted? Answered by tzumainn: the cluster name
   is also the key its secrets are expected under, such as
   `cluster/se-staging-workload0/portworx` (set per cluster in the oac-apps
   values, e.g. `remoteKey`), so renaming it to `workload0-staging` left those
   secrets missing. The name therefore has to be one string everywhere: the
   DNS label, the HostedCluster and ManagedCluster, the oac-apps directory, and
   the Secrets Manager paths and IAM policies in moc-aws. The decision resolves this by making the key one string everywhere it is a key
   (`workload0-se-dev`) and the cluster name bare (`workload0`); the values give
   the key explicitly, once. Choose it before anything is created.
   Every name, with the two candidate forms side by side, is in
   [SE-DEV-NAMES.md](SE-DEV-NAMES.md), the decided names.
7. **Still open: the ADR's examples.** The ADR still shows
   `workload0-staging.se`, which prod no longer uses. The ADR
   should match what was built.

## Phases

0. **Decisions.** Answer question 6 and see whether the ADR changes. The oac-apps
   directory is `hub-se-dev`, by the ADR's `<cluster>-<environment>` key (prod's `se-prod-hub` is environment-first and is not renamed); path
   A or B below.
1. **moc-aws and moc-dns, modelled on prod's PRs** (moc-aws #90, #98, #101 to
   #103). Three zones in `hosted-zones.tf`; the hub's records, the delegation
   records for the two HCP zones and the `s3` record; the hub's cert-manager and
   external-dns policies and IAM users (`cert-manager-policies.tf`,
   `external-dns-policies.tf`, `iam-users.tf`), and the hosted-cluster OIDC
   roles, for the new names. In moc-dns, the NS records for
   `se-dev.massopen.cloud`.
2. **moc-keycloak.** New redirect URIs and client IDs for the OpenShift OIDC
   client and the Quay client (`client_quay.tf`, `main.tf`).
3. **Secrets Manager.** Three families, each keyed by a cluster name:
   `cluster/compliant-dev-infra/*` becomes `cluster/hub-se-dev/*`; each hosted
   cluster's own secrets `cluster/compliant-dev-workload0/*` (portworx,
   pure-cosi, nfs-tls-ca and the like) become `cluster/<cluster>/*`; and the
   hub's copies of a hosted cluster's access, which `charts/hosted-cluster`
   writes and reads, become `cluster/hub-se-dev/hostedcluster/<cluster>/*`
   (kubeadmin, keycloak-oidc). The `remoteKey`s in the oac-apps values and
   the ExternalSecrets change with them.
4. **oac-apps, merged before the rebuild.** Rename `values/compliant-dev-infra`
   to `values/hub-se-dev`, its hosted-cluster directories to
   `values/hub-se-dev/<cluster>`, and `hosted-clusters/compliant-dev-infra` to
   `hosted-clusters/hub-se-dev`; update the applicationset test fixtures and the
   charts that hardcode names: etcd-backup, pure-cosi, user-projects,
   platform-hardening, quay, portworx and `scripts/check_alert_routing.py`.
   About 74 files and 185 references.
5. **Rebuild.** See below.
6. **Afterwards.** The 27 files under `compliance/` (runbooks, TEST-MAP,
   baseline files `baseline-compliant-dev-*`), the harness inventory, local
   kubeconfig names (`~/kubeadmin-hub-se-dev` and so on, as `~/kubeadmin-se-prod-hub`),
   the harness `clusters/*.yml`, ACS cluster names, the IS&T deck and the cluster
   diagram.

## The rebuild

A cluster's name and base domain are fixed when it is installed. The hub cannot be
renamed in place, and both hosted clusters' control planes run on it, so a rename
is a rebuild of the whole environment, in this order:

1. hub, following NEW-HUB-RUNBOOK with the new names;
2. workload0, whose bare-metal workers are re-provisioned as agents;
3. andalusia, whose VMs run on workload0.

Everything that lives outside the clusters survives: the Tang server, the
FlashBlade buckets and Quay's blobs. What the hub holds and loses unless it is
kept elsewhere: the ACS Central database, Loki and Quay's Postgres (on NFS: check
what is retained).

**Path A, rebuild** under the new names, ideally when a rebuild is happening for
another reason. **Path B, alias:** keep the installed names and add the new ones as
additional ingress and API names with cert-manager certificates. It is cheap and
reversible, but the installed names persist internally, so it is not a rename.

## Verification after the rebuild

Harness run on all three clusters, forced Compliance Operator rescans compared
with the pre-rename baselines, ACS sensors reporting, Argo CD applications healthy
(the new hub's Argo reaches the spokes through the new ManagedCluster names), and
the performance tests rerun, since the hardware is reinstalled.

## Permission

The rebuild tears down clusters and needs an explicit go-ahead. Phases 1 to 4 do
not touch a running cluster and can be prepared ahead of it.
