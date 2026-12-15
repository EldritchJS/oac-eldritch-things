# se-dev: every name, for review

*Proposal for Lars to review, 2026-12-15. It lists each identifier the se-dev
environment will carry, and the one decision that is still open. Built from
the ADR (CCI-MOC/ops-docs#71) and from what prod actually did (`se-prod-hub`,
`se-core`, `se-staging-workload0`), read from moc-aws main, moc-dns main and
the clusters. The how and the order are in
[SE-DEV-RENAME-PLAN.md](SE-DEV-RENAME-PLAN.md); this file is only names.*

Today's clusters: hub `compliant-dev-infra`, hypervisor and hosted cluster
`compliant-dev-workload0`, VM cluster `andalusia`.

## 1. The one open decision: hosted cluster names

Lars's point: the FQDN already carries the environment
(`workload0.se-dev.massopen.cloud`), so the hostname need not repeat it
(`se-dev-workload0.se-dev.massopen.cloud`). Agreed for DNS. The difficulty is
that the hosted cluster's name is also a key in places shared by every
environment, so it has to be unique there.

**What is shared across environments** (checked against moc-aws main):

- **One OIDC bucket**, `oac-clusters-oidc`. A cluster's issuer is
  `.../oac-clusters-oidc/<name>`, and `setup-oidc.sh` uploads under it.
- **One moc-aws OpenTofu root.** Its `openshift-oidc` module is keyed by
  `cluster_name` and makes that cluster's `eso-<name>` and
  `cert-manager-<name>` roles. Prod's entries are `se-prod-hub`,
  `se-staging-workload0` and `se-core`: the AWS key has been the cluster's
  own name, every time.
- **A hosted cluster's own secrets**, `cluster/<name>/portworx`, `pure-cosi`,
  `nfs-tls-ca` and so on, set per cluster as `remoteKey` in the oac-apps
  values. (The hub's copies, `cluster/<hub>/hostedcluster/<name>/...`, include
  the hub and cannot collide.)
- **The FlashBlade realm**, named after the cluster (runbook 2.4).
- Tzu-Mainn's account of moc-aws#101: renaming `workload0-staging` to
  `se-staging-workload0` was a revert because the name is also the secrets'
  key (`cluster/se-staging-workload0/portworx`), and the rename left them
  missing. The name had to be one string everywhere.

A bare `workload0` (or `andalusia`, which is bare in moc-aws today) in two
environments would be the same OIDC path, the same roles, the same secret
paths and the same realm.

| | A. Bare name, AWS key `<cluster>-se-dev` (Lars) | B. `se-dev-<cluster>` everywhere (prod's form) |
|---|---|---|
| DNS | `workload0.se-dev.massopen.cloud` | `se-dev-workload0.se-dev.massopen.cloud` |
| HostedCluster, NodePool, ManagedCluster | `workload0` | `se-dev-workload0` |
| OIDC path, `cluster_name`, roles, secrets, realm | `workload0-se-dev` | `se-dev-workload0` |
| Strings that must agree | Two names per cluster, written down in four places (below) | One |
| Unique across environments | Yes, through the AWS key | Yes |
| Matches prod | DNS and key differ from `se-staging-workload0` | Yes |

Under A the mapping has to be stated in each of: the hosted-cluster values'
`issuerURL`; the `remoteKey`s for each secret; the moc-aws `cluster_name`; and
the `CLUSTER_NAME` given to `setup-oidc.sh`. Miss one and the failure is
silent (the moc-aws#101 failure). It works, because the chart already takes an
`issuerURL` override and `setup-oidc.sh` takes the name as a variable.

Two questions A raises:

- **Order.** Prod's keys put the environment first (`se-prod-hub`). A puts it
  last (`workload0-se-dev`). Should the AWS key be `se-dev-workload0`, as in B,
  with only the DNS and OpenShift name bare? That keeps one key style across
  environments.
- **Hub and standalone clusters.** `hub` and `core` are installed under those
  names but keyed as `se-prod-hub` and `se-core`. A would give `hub-se-dev`.
  Keep `se-dev-hub`, as prod?

Our recommendation is B, or A with the environment-first key, because the
hosted cluster then has the same key style as prod and a single obvious
mapping. This is Lars's call.

## 2. Names fixed whichever form is chosen

**Environment.** `se-dev`; base domain `se-dev.massopen.cloud` ("se" is secure
enclave). Delegation is static NS records in moc-dns, as for `se`.

**Zones (three, as prod).** `se-dev.massopen.cloud`,
`hcp.hub.se-dev.massopen.cloud`, `hcp-int.hub.se-dev.massopen.cloud`.
external-dns writes the two `hcp` zones; the environment zone is OpenTofu.

**The hub.** Installed as `hub`; everything else is keyed `se-dev-hub`, as
`se-prod-hub` is.

| Identifier | Today (`compliant-dev-infra`) | se-dev |
|---|---|---|
| Installed cluster name | `compliant-dev-infra` | `hub` |
| Domain | `compliant-dev-infra.nist.int.massopen.cloud` | `hub.se-dev.massopen.cloud` |
| API, api-int, apps | `api.`, `api-int.`, `*.apps.` + the old domain | `api.`, `api-int.`, `*.apps.hub.se-dev.massopen.cloud` |
| Object storage record | `s3.compliant-dev-infra...` (ClusterIP) | `s3.hub.se-dev.massopen.cloud` |
| oac-apps directories | `values/`, `hosted-clusters/compliant-dev-infra` | `values/se-dev-hub`, `hosted-clusters/se-dev-hub` |
| oac-infra | `hub-images/group_vars/compliant-dev-infra`, inventory entry | `se-dev-hub` |
| Bastion boot media | `/srv/boot/compliant-dev-infra`, its `-agent` ISO | `/srv/boot/se-dev-hub`, `se-dev-hub-agent.x86_64.iso` |
| Secrets Manager | `cluster/compliant-dev-infra/*` | `cluster/se-dev-hub/*` (`kubeadmin`, `sshkey`, `etcd`, `portworx`, `nfs`, `keycloak`, `nfs-tls-ca`, `etcd-backup-volume`) |
| moc-aws `cluster_name`, roles, OIDC path | `compliant-dev-infra` | `se-dev-hub`: `eso-se-dev-hub`, `cert-manager-se-dev-hub`, `.../oac-clusters-oidc/se-dev-hub` |
| FlashBlade realm | `compliant-dev-infra` | `se-dev-hub` |
| Keycloak client redirect | `oauth-openshift.apps.compliant-dev-infra.../mocsso` | `https://oauth-openshift.apps.hub.se-dev.massopen.cloud/oauth2callback/mocsso` |
| ACS cluster name (hub's SecuredCluster) | `compliant-dev-infra` | `se-dev-hub` (to confirm against prod's) |
| Local kubeconfig, baseline file | `~/kubeadmin-compliant-dev-infra`, `baseline-compliant-dev-infra.txt` | `~/kubeadmin-se-dev-hub`, `baseline-se-dev-hub.txt` |
| Tang | `tang.massopen.cloud` | unchanged |

**What the hub resolves for each hosted cluster** (wildcards, no record per
cluster): `oauth-<name>`, `konnectivity-<name>` and `ignition-<name>` under
`hcp.hub.se-dev.massopen.cloud` and `hcp-int.hub.se-dev.massopen.cloud`. A
hosted cluster's kubeconfig still points at HyperShift's
`api-internal-<name>.hcp-int.hub.se-dev...`.

## 3. The two hosted clusters, in each form

`<key>` is the AWS key: `workload0-se-dev` under A, `se-dev-workload0` under B.
`andalusia` follows the same pattern (`andalusia-se-dev` or `se-dev-andalusia`).

| Identifier | A | B |
|---|---|---|
| API | `api.workload0.se-dev.massopen.cloud` | `api.se-dev-workload0.se-dev.massopen.cloud` |
| api-int, `*.apps`, `s3` | the same pattern under that label | the same pattern under that label |
| HostedCluster, NodePools, ManagedCluster, HyperShift namespace | `workload0`, `clusters-workload0` | `se-dev-workload0`, `clusters-se-dev-workload0` |
| ACS cluster name | `workload0` | `se-dev-workload0` |
| oac-apps | `values/se-dev-hub/workload0`, `hosted-clusters/se-dev-hub/workload0` | the same with `se-dev-workload0` |
| Hub's copies of its secrets | `cluster/se-dev-hub/hostedcluster/workload0/{kubeadmin,keycloak-oidc}` | `.../hostedcluster/se-dev-workload0/...` |
| Its own secrets | `cluster/<key>/{portworx,pure-cosi,nfs-tls-ca,...}` | `cluster/se-dev-workload0/...` |
| moc-aws `cluster_name`, roles, issuer | `<key>` | `<key>` |
| FlashBlade realm | `<key>` | `<key>` |
| Keycloak redirect | from the HostedCluster's `oauthCallbackURLTemplate` with `workload0` | the same with `se-dev-workload0` |
| Local kubeconfig, baseline | `~/kubeadmin-workload0-se-dev`, `baseline-workload0-se-dev.txt` (a bare `~/kubeadmin-workload0` would clash with another environment's) | `~/kubeadmin-se-dev-workload0` |

## 4. For the ADR

- The ADR's example `workload0-staging.se.massopen.cloud` is not what prod
  uses (`se-staging-workload0`, after moc-aws#101). It should match what was
  built, whichever form is chosen here.
- It should say that the cluster name is also the key in the shared OIDC
  bucket, the moc-aws module, Secrets Manager and the realm, and so has to be
  unique across environments.

## 5. Not changing

Tang (`tang.massopen.cloud`), the FlashBlade buckets and Quay's blobs.
Prod is not renamed by any of this.
