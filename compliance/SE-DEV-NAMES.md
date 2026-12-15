# se-dev names

What each thing in se-dev will be called. For review. The reasons and the
order of work are in [SE-DEV-RENAME-PLAN.md](SE-DEV-RENAME-PLAN.md).

**One name is undecided:** the hosted clusters (section 3). Option A is a bare
name with an environment-suffixed AWS key; option B is `se-dev-<cluster>`
everywhere, as prod does.

## 1. Environment

| | Name |
|---|---|
| Environment | `se-dev` |
| Base domain | `se-dev.massopen.cloud` |
| Zones | `se-dev.massopen.cloud`, `hcp.hub.se-dev.massopen.cloud`, `hcp-int.hub.se-dev.massopen.cloud` |

## 2. Hub (today `compliant-dev-infra`)

| What | Name |
|---|---|
| Installed cluster name | `hub` |
| Domain | `hub.se-dev.massopen.cloud` |
| API | `api.hub.se-dev.massopen.cloud` |
| API, internal | `api-int.hub.se-dev.massopen.cloud` |
| Apps | `*.apps.hub.se-dev.massopen.cloud` |
| Object storage | `s3.hub.se-dev.massopen.cloud` |
| oac-apps | `values/se-dev-hub`, `hosted-clusters/se-dev-hub` |
| oac-infra | `hub-images/group_vars/se-dev-hub` |
| Boot media | `/srv/boot/se-dev-hub`, `se-dev-hub-agent.x86_64.iso` |
| Secrets Manager | `cluster/se-dev-hub/*` |
| moc-aws cluster name | `se-dev-hub` |
| AWS roles | `eso-se-dev-hub`, `cert-manager-se-dev-hub` |
| OIDC path | `oac-clusters-oidc/se-dev-hub` |
| FlashBlade realm | `se-dev-hub` |
| Keycloak redirect | `https://oauth-openshift.apps.hub.se-dev.massopen.cloud/oauth2callback/mocsso` |
| ACS cluster name | `se-dev-hub` (to confirm against prod) |
| Local kubeconfig | `~/kubeadmin-se-dev-hub` |
| Baseline file | `baseline-se-dev-hub.txt` |
| Tang | `tang.massopen.cloud` (unchanged) |

## 3. Hosted clusters

Today `compliant-dev-workload0` and `andalusia`. Shown for workload0;
`andalusia` follows the same pattern.

| What | A: bare name, Lars's | B: prod's form |
|---|---|---|
| Cluster name (HostedCluster, NodePool, ManagedCluster, ACS) | `workload0` | `se-dev-workload0` |
| Domain | `workload0.se-dev.massopen.cloud` | `se-dev-workload0.se-dev.massopen.cloud` |
| API, api-int, apps, s3 | `api.`, `api-int.`, `*.apps.`, `s3.` + domain | the same |
| oac-apps | `values/se-dev-hub/workload0`, `hosted-clusters/se-dev-hub/workload0` | `.../se-dev-workload0` |
| Hub's copies of its secrets | `cluster/se-dev-hub/hostedcluster/workload0/*` | `.../se-dev-workload0/*` |
| AWS key (own secrets, moc-aws name, OIDC path, roles, realm) | `workload0-se-dev` | `se-dev-workload0` |
| Local kubeconfig | `~/kubeadmin-workload0-se-dev` | `~/kubeadmin-se-dev-workload0` |
| Baseline file | `baseline-workload0-se-dev.txt` | `baseline-se-dev-workload0.txt` |

`andalusia` is `andalusia` and `andalusia-se-dev` under A, and
`se-dev-andalusia` under B.

## 4. Hostnames the hub resolves for each hosted cluster

No record per cluster; wildcards cover them:
`oauth-<name>`, `konnectivity-<name>` and `ignition-<name>`, under
`hcp.hub.se-dev.massopen.cloud` and `hcp-int.hub.se-dev.massopen.cloud`.
