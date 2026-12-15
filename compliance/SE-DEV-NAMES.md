# se-dev names

What each thing in se-dev will be called. For review. The reasons and the
order of work are in [SE-DEV-RENAME-PLAN.md](SE-DEV-RENAME-PLAN.md).

**Convention:** a cluster's key is `<cluster>-<environment>`, as in
`cluster/hub-se-dev/...`, per the ADR,
[CCI-MOC/ops-docs#71](https://github.com/CCI-MOC/ops-docs/pull/71) (being
updated to say so). "Key" means every identifier that has to be unique across
environments: the Secrets Manager path, the moc-aws cluster name and its
roles, the OIDC path, the FlashBlade realm, and the oac-apps directory.
DNS names use the bare cluster name, since the environment is already in the
domain.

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
| Key | `hub-se-dev` |
| oac-apps | `values/hub-se-dev`, `hosted-clusters/hub-se-dev` |
| oac-infra | `hub-images/group_vars/hub-se-dev` |
| Boot media | `/srv/boot/hub-se-dev`, `hub-se-dev-agent.x86_64.iso` |
| Secrets Manager | `cluster/hub-se-dev/*` |
| moc-aws cluster name | `hub-se-dev` |
| AWS roles | `eso-hub-se-dev`, `cert-manager-hub-se-dev` |
| OIDC path | `oac-clusters-oidc/hub-se-dev` |
| FlashBlade realm | `hub-se-dev` |
| Keycloak redirect | `https://oauth-openshift.apps.hub.se-dev.massopen.cloud/oauth2callback/mocsso` |
| ACS cluster name | `hub-se-dev` (to confirm) |
| Local kubeconfig | `~/kubeadmin-hub-se-dev` |
| Baseline file | `baseline-hub-se-dev.txt` |
| Tang | `tang.massopen.cloud` (unchanged) |

## 3. Hosted clusters

Today `compliant-dev-workload0` and `andalusia`. Shown for workload0;
`andalusia` follows the same pattern (`andalusia`, key `andalusia-se-dev`).

| What | Name |
|---|---|
| Cluster name (HostedCluster, NodePool, ManagedCluster) | `workload0` |
| Domain | `workload0.se-dev.massopen.cloud` |
| API, api-int, apps, s3 | `api.`, `api-int.`, `*.apps.`, `s3.` + the domain |
| Key | `workload0-se-dev` |
| Its own secrets | `cluster/workload0-se-dev/*` |
| moc-aws cluster name, roles | `workload0-se-dev`, `eso-workload0-se-dev`, `cert-manager-workload0-se-dev` |
| OIDC path | `oac-clusters-oidc/workload0-se-dev` |
| FlashBlade realm | `workload0-se-dev` |
| oac-apps | `values/hub-se-dev/workload0`, `hosted-clusters/hub-se-dev/workload0` |
| Hub's copies of its secrets | `cluster/hub-se-dev/hostedcluster/workload0/*` |
| ACS cluster name | `workload0` (to confirm) |
| Local kubeconfig | `~/kubeadmin-workload0-se-dev` |
| Baseline file | `baseline-workload0-se-dev.txt` |

The cluster name and its key differ here (`workload0`, `workload0-se-dev`), so
the hosted-cluster values have to give the key explicitly where the chart would
otherwise use the cluster name: the OIDC `issuerURL`, and the `remoteKey` of
each secret. That mapping is written once, in the cluster's values.

## 4. Hostnames the hub resolves for each hosted cluster

No record per cluster; wildcards cover them: `oauth-<name>`,
`konnectivity-<name>` and `ignition-<name>`, under
`hcp.hub.se-dev.massopen.cloud` and `hcp-int.hub.se-dev.massopen.cloud`.

## 5. Questions for the ADR

- Prod's keys are environment-first (`se-prod-hub`, `se-staging-workload0`,
  `se-core`). Under this convention they would be `hub-se-prod` and so on. Do
  they stay as they are, as documented exceptions, or are they renamed?
- The hub's copies of a hosted cluster's secrets are under the hub, so they
  could use the bare name (`.../hostedcluster/workload0/*`, as above) or the
  key. Which?
- The ADR's example `workload0-staging.se.massopen.cloud` is not what prod
  uses.
