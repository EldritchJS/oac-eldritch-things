# Renaming compliant-dev to se-dev

Scope: the compliant-dev hub (`compliant-dev-infra`), `compliant-dev-workload0`
and `andalusia`. Nothing else.

The naming and DNS layout is set by the ADR in CCI-MOC/ops-docs#71
("Standardizing domain resource records for OpenShift clusters"), still open
at head `86b6eef` (2026-12-09), and by the key convention it is being updated
to carry: a cluster's key is `<cluster>-<environment>`. Prod (`se`) is not the
pattern; where this plan once followed it, it now follows the ADR. "se"
stands for secure enclave. Every name is in [SE-DEV-NAMES.md](SE-DEV-NAMES.md).

This builds se-dev, not prod.

## Roles, so the names survive the rename

| Role | Today | After |
| --- | --- | --- |
| Hub cluster | `compliant-dev-infra` | installed as `hub`; repo directory and secrets `hub-se-dev` |
| Hypervisor cluster (also a hosted cluster) | `compliant-dev-workload0` | `workload0`, key `workload0-se-dev` (question 6) |
| Hosted cluster | `andalusia` | `andalusia`, key `andalusia-se-dev` (question 6) |

The environment is `se-dev`; its base domain is `se-dev.massopen.cloud`, as the
ADR's example. Records in the environment zone are managed through the
OpenTofu configuration in moc-aws. Delegation to it: see question 5.

## Target records

Hub, base domain `hub.se-dev.massopen.cloud` (the ADR's hub records, plus
`api-int`, which it lists as needed for a hub):

| Record | Today |
| --- | --- |
| `api.hub.se-dev.massopen.cloud` | `api.compliant-dev-infra.nist.int.massopen.cloud` |
| `api-int.hub.se-dev.massopen.cloud` | `api-int.compliant-dev-infra.nist.int...` |
| `*.apps.hub.se-dev.massopen.cloud` | `*.apps.compliant-dev-infra.nist.int...` |
| `s3.hub.se-dev.massopen.cloud` | `s3.compliant-dev-infra.nist.int...` (a ClusterIP, resolves only in-cluster) |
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
`hcp-int.nist.int`) become three again: `se-dev.massopen.cloud`,
`hcp.hub.se-dev.massopen.cloud` and `hcp-int.hub.se-dev.massopen.cloud`.
They are not one zone.

## Questions

1. **Hub `api-int`.** Answered by the ADR, which lists an internal API endpoint
   for a hub. Use `api-int.hub.se-dev.massopen.cloud`.
2. **ignition-server name.** The ADR gives `ignition-server.<cluster>.hcp-int.hub...`
   (and `ignition-server-<cluster>` in its prose); the `*.hcp-int.hub...`
   wildcard resolves every form, so HyperShift's name works without a record
   per cluster.
3. **S3 endpoint.** The ADR has `s3.hub.<environment>` for a hub and
   `s3.<cluster>.<environment>` for a spoke: a record in the environment zone
   pointing at the in-cluster address.
4. **external-dns.** The ADR lists the external DNS operator as creating a
   hosted cluster's records, and says each zone must have a single mechanism.
   This plan reads that as: the environment zone is OpenTofu, and
   `hcp.hub.se-dev...` and `hcp-int.hub.se-dev...` are external-dns's.
5. **Delegation.** Open in the ADR ("What's still missing"): move
   `massopen.cloud` into moc-aws, or use another parent domain. Until it
   decides, this plan assumes static NS records for `se-dev.massopen.cloud` in
   moc-dns, a PR with its approvals.
6. **Decided 2026-12-15 (ADR, ops-docs#71): a cluster's key is
   `<cluster>-<environment>`; the cluster and its DNS name are bare.** The key
   is every identifier that has to be unique across environments: the Secrets
   Manager path, the moc-aws cluster name and its roles, the OIDC path, the
   FlashBlade realm and the oac-apps directory. Those are shared (one OIDC
   bucket, one moc-aws root), and a cluster's secrets are expected under its
   key (tzumainn: a renamed cluster left its `cluster/<name>/portworx`
   secrets missing). So the key is one string wherever it is a key
   (`workload0-se-dev`), the cluster name is bare (`workload0`), and the
   hosted-cluster values give the key explicitly, once. Choose it before
   anything is created. The names are in [SE-DEV-NAMES.md](SE-DEV-NAMES.md).
7. **Open: the ADR's examples.** The ADR shows `workload0.se` and
   `workload0-staging.se`; it should also state the key convention.

## Phases

0. **Decisions.** Answer question 6 and see whether the ADR changes. The oac-apps
   directory is `hub-se-dev`, by the ADR's `<cluster>-<environment>` key; path
   A or B below.
1. **moc-aws and moc-dns.** Three zones in `hosted-zones.tf`; the hub's records, the delegation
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
   kubeconfig names (`~/kubeadmin-hub-se-dev` and so on),
   the harness `clusters/*.yml`, ACS cluster names, the IS&T deck and the cluster
   diagram.

## The rebuild

A cluster's name and base domain are fixed when it is installed. The hub cannot be
renamed in place, and both hosted clusters' control planes run on it, so a rename
is a rebuild of the whole environment, in this order:

1. hub, following HUB-AND-CLUSTER-RUNBOOK with the new names;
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
