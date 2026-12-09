# Renaming compliant-dev to se-dev

Scope: the compliant-dev hub (`compliant-dev-infra`), `compliant-dev-workload0`
and `andalusia`. Nothing else.

The naming and DNS layout is set by the ADR in CCI-MOC/ops-docs#71
("Standardizing domain resource records for OpenShift clusters"). It is still
open. This plan follows the ADR as written at head `86b6eef` (2026-12-09) and
has to be re-checked against whatever merges. "se" stands for secure enclave.

## Roles, so the names survive the rename

| Role | Today | After |
| --- | --- | --- |
| Hub cluster | `compliant-dev-infra` | `hub` |
| Hypervisor cluster (also a hosted cluster) | `compliant-dev-workload0` | `workload0` |
| Hosted cluster | `andalusia` | `andalusia` |

The environment is `se-dev`. Its base domain is `se-dev.massopen.cloud`: one
hosted zone for the whole environment, with every record managed through the
OpenTofu configuration in moc-aws and none through moc-dns.

## Target records (from the ADR)

Hub, base domain `hub.se-dev.massopen.cloud`:

| Record | Today |
| --- | --- |
| `api.hub.se-dev.massopen.cloud` | `api.compliant-dev-infra.nist.int.massopen.cloud` |
| `api-int.hub.se-dev.massopen.cloud` (see question 1) | `api-int.compliant-dev-infra.nist.int...` |
| `*.apps.hub.se-dev.massopen.cloud` | `*.apps.compliant-dev-infra.nist.int...` |
| `s3.hub.se-dev.massopen.cloud` | `s3.compliant-dev-infra.nist.int...` (ClusterIP, resolves only in-cluster) |
| `*.hcp.hub.se-dev.massopen.cloud` | zone `hcp.nist.int.massopen.cloud` |
| `*.hcp-int.hub.se-dev.massopen.cloud` | zone `hcp-int.nist.int.massopen.cloud` |

Each hosted cluster (`workload0`, `andalusia`), base domain
`<cluster>.se-dev.massopen.cloud`:

| Record | Today (workload0) |
| --- | --- |
| `api.<cluster>.se-dev.massopen.cloud` | `api-external-compliant-dev-workload0.hcp-int.nist.int...` |
| `api-int.<cluster>.se-dev.massopen.cloud` | `api-internal-compliant-dev-workload0.hcp-int.nist.int...` |
| `*.apps.<cluster>.se-dev.massopen.cloud` | `*.apps.compliant-dev-workload0.hcp.nist.int...` |
| `s3.<cluster>.se-dev.massopen.cloud` | `s3.compliant-dev-workload0.hcp.nist.int...` |

Names the hub resolves for each hosted cluster, through the hub's wildcards:

- `oauth-<cluster>.hcp.hub.se-dev.massopen.cloud`
- `konnectivity-<cluster>.hcp-int.hub.se-dev.massopen.cloud`
- the ignition-server name (see question 2)

The three separate zones per environment today (`nist.int`, `hcp.nist.int`,
`hcp-int.nist.int`) collapse into the single `se-dev` zone.

## Questions for Lars before anything is built

1. **Hub `api-int`.** The ADR's "hub also needs" table lists
   `api-int.<cluster>.<domain>`, but the "Hub clusters" record list omits it.
   Hosted clusters reach the hub through it, so the expected name is
   `api-int.hub.se-dev.massopen.cloud`.
2. **ignition-server name.** The "need" section has `ignition-server-<cluster>`
   (hyphen); the standard has `ignition-server.<cluster>.hcp-int.hub...` (dot).
   HyperShift generates the hyphen form.
3. **S3 endpoint.** The "need" table says `s3.apps.<cluster>`; the standard says
   `s3.hub...` and `s3.<cluster>...`. The review thread settled on the standard;
   noted here so it is not built the other way.
4. **external-dns operator.** Today it writes each hosted cluster's records into
   the hcp zones. The ADR derives all records from IP inputs in a moc-aws module
   and says management mechanisms cannot be mixed. Does the operator stop
   creating records for this environment?
5. **Delegation.** `se-dev.massopen.cloud` needs NS delegation from
   `massopen.cloud`, which is in moc-dns. Moving that zone to moc-aws, or using a
   different parent domain, is the ADR's own open question.

## Phases

0. **Decisions.** ADR merged or its final form known; answers to the five
   questions; whether the oac-apps values directory is `se-dev-hub` (following
   `se-prod-hub`); path A or B below.
1. **moc-aws and moc-dns.** The `se-dev` zone and its delegation; the records
   above through a module taking IPs as inputs; per-cluster cert-manager and
   external-dns policies, IAM users and the hosted-cluster OIDC roles re-derived
   for the new names (`main.tf`, `cert-manager-policies.tf`,
   `external-dns-policies.tf`, `iam-users.tf`, `hosted-zones.tf`).
2. **moc-keycloak.** New redirect URIs and client IDs for the OpenShift OIDC
   client and the Quay client (`client_quay.tf`, `main.tf`).
3. **Secrets Manager.** `cluster/compliant-dev-infra/*` and
   `cluster/compliant-dev-workload0/*` (keycloak-oidc, keycloak-oidc-quay,
   pure-cosi, portworx, nfs-tls-ca, sshkey, hostedcluster/...) move to the new
   cluster names, and the ExternalSecrets that read them change with them.
4. **oac-apps, merged before the rebuild.** Rename `values/compliant-dev-infra`
   and its subdirectories; update the applicationset test fixtures and the charts
   that hardcode names: etcd-backup, pure-cosi, user-projects, platform-hardening,
   quay, portworx and `scripts/check_alert_routing.py`. About 74 files and 185
   references.
5. **Rebuild.** See below.
6. **Afterwards.** The 27 files under `compliance/` (runbooks, TEST-MAP,
   baseline files `baseline-compliant-dev-*`), the harness inventory, local
   kubeconfig names, the harness `clusters/*.yml`, ACS cluster names, the IS&T
   deck and the cluster diagram.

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
