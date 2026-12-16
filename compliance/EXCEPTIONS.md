# Register of exceptions and POA&M items

MOC-issues [#778](https://github.com/CCI-MOC/MOC-issues/issues/778). One place
to start from for the SSP: every exception we carry, where its reasoning lives,
and what would end it. It indexes the sources instead of copying them, so the
reasoning is written once.

Two kinds of entry:

- **Exception:** a control or check we do not meet as written, with the reason
  and the evidence that the intent is met another way. The reason lives next to
  the thing it excuses (a tailored profile, an accepted list), so a test and its
  excuse change in the same commit.
- **POA&M item:** a gap we have not closed, with the plan or the decision not to.

The generated sections below are rebuilt by `tests/exceptions-register.py`.
Run it after changing any source. The POA&M table is written by hand.

## POA&M items

Status is what the linked source records, with its date. It is not re-checked
here, so confirm before quoting it in the SSP.

| Item | Control area | Recorded in | Plan or decision | Issue |
| --- | --- | --- | --- | --- |
| Operators run with a cluster-wide `*` ClusterRole: `portworx-operator` (Pure) and `rhacs-operator` (Red Hat) | AC-6 | [PRIVILEGED-WORKLOADS.md](PRIVILEGED-WORKLOADS.md) entries 8 and 9 | Accepted as vendor design. Compensating: egress limited to the API and DNS, only cluster-admins can change their deployments, ACS watches them. Ask Pure for a least-privilege role and re-check both at upgrades | [#769](https://github.com/CCI-MOC/MOC-issues/issues/769) |
| Shared `kubeadmin` login still exists | AC-2, IA-2 | [nist-dev-infra/RUNBOOK.md](nist-dev-infra/RUNBOOK.md) | Known gap, decided 2026-10-26. Needs SSO cluster-admin groups first (the `cluster-admins` chart) | [#755](https://github.com/CCI-MOC/MOC-issues/issues/755) |
| Default-deny NetworkPolicies missing in operator-managed namespaces | SC-7 | [tests/networkpolicy-default-deny-accepted.txt](tests/networkpolicy-default-deny-accepted.txt), [HUB-AND-CLUSTER-RUNBOOK.md](HUB-AND-CLUSTER-RUNBOOK.md) 4.14 | Ingress being closed namespace by namespace (oac-apps #308); egress not yet measured | [#756](https://github.com/CCI-MOC/MOC-issues/issues/756) |
| No cluster-wide egress proxy (`cluster-wide-proxy-set`) | SC-7 | [HUB-AND-CLUSTER-RUNBOOK.md](HUB-AND-CLUSTER-RUNBOOK.md), [nist-dev-infra/README.md](nist-dev-infra/README.md) | None planned | [#771](https://github.com/CCI-MOC/MOC-issues/issues/771) |
| etcd encryption on hubs built before it was enabled at install | SC-28 | [nist-dev-infra/RUNBOOK.md](nist-dev-infra/RUNBOOK.md) | Decided 2026-10-24: enable at install on replacement hubs, where etcd starts empty | |
| Operators without a vendor FIPS flag, kept by decision | SC-13 | [tests/operator-fips-accepted.txt](tests/operator-fips-accepted.txt), [tests/operator-fips-compliant-dev-2026-12-10.md](tests/operator-fips-compliant-dev-2026-12-10.md) | One decision and one POA&M item per operator; unflagged and undecided fails T-18 | [#746](https://github.com/CCI-MOC/MOC-issues/issues/746) [#747](https://github.com/CCI-MOC/MOC-issues/issues/747) |
| FlashBlade crypto in transit and PX-CSI FIPS depend on the vendor | SC-8, SC-13 | [tests/operator-fips-inventory.md](tests/operator-fips-inventory.md), [tests/fips-cmvp-certificates.md](tests/fips-cmvp-certificates.md) | Vendor-dependent gap; the POA&M treats the in-transit path as having no certified module | [#743](https://github.com/CCI-MOC/MOC-issues/issues/743) |
| Switch firmware not covered by a certificate | SC-13 | [tests/fips-cmvp-certificates.md](tests/fips-cmvp-certificates.md) | Switches carry no CUI at rest; record as POA&M | |
| File integrity (AIDE) not deployed on hosted workers | SI-7 | [OPERATIONS.md](OPERATIONS.md) | Waiting on RFE-8168; deploying now would be an SSP workaround | [#773](https://github.com/CCI-MOC/MOC-issues/issues/773) |
| `openshift-api-server-audit-log-path` rule disabled | AU-9, CM-6 | tailored profiles, below | Scanner bug OCPBUGS-126610. Fixed in upstream content 2026-09-26, but the content shipped on the compliant-dev hub on 2026-12-10 still fails it; re-enable when a content image with the fix ships. `verify.sh` T-03 checks the real path meanwhile | [#770](https://github.com/CCI-MOC/MOC-issues/issues/770) |
| RHTPA server is not a FIPS build | SC-13 | [RHADS-PLAN.md](RHADS-PLAN.md) | Ask Red Hat; POA&M, or leave it out until fixed | [#744](https://github.com/CCI-MOC/MOC-issues/issues/744) |
| Five Deployments on compliant-dev-workload0 without CPU and memory requests and limits (`ocp4-moderate-resource-requests-limits-in-deployment`): `rekor-redis` and `trillian-db` (RHTAS), `authorino` and `kuadrant-console-plugin` (Kuadrant), `echo` (the Connectivity Link test app) | SC-6, CM-6 | [#882](https://github.com/CCI-MOC/MOC-issues/issues/882) | The other six RHTAS Deployments get limits from CCI-MOC/oac-apps#415. The Securesign CRD has no field for Rekor's Redis or Trillian's MySQL, and Authorino and the console plugin take no resources through their custom resources, so the operators would revert a hand edit. `echo` is a hand-applied test app that is not in git: bring it into the connectivity-link chart or remove it. The hub fails the same rule for its own Deployments and has not been examined | [#882](https://github.com/CCI-MOC/MOC-issues/issues/882) |
| The ACS operator's `SecuredCluster` and `Central` can be written from any namespace with `edit` or `admin` (RHSB-2026-022, CVE-2026-127925): under OLMv0 the operator's roles aggregate into those roles, and a SecuredCluster gets the sensor account cluster-wide roles. The `pipeline` account can create one. From operator 5.0.2 the same aggregation makes the operator taint every new SecuredCluster (`Tainted=True`, `UnsafeRBAC`) | AC-6, CM-5 | [oac-apps #421](https://github.com/CCI-MOC/oac-apps/pull/421) (admission policy), [MOC-issues #937](https://github.com/CCI-MOC/MOC-issues/issues/937) (parked: OLMConfig, OpenShift 5.0 only), [HUB-AND-CLUSTER-RUNBOOK.md](HUB-AND-CLUSTER-RUNBOOK.md) 4.11a, [tests/verify.sh](tests/verify.sh) T-34 and T-35 | Write path closed by the admission policy on all five clusters (2026-12-14; T-34 passes on the two dev clusters). The roles stay open on OpenShift 4.22: its OLMConfig has no `roleAggregation` field (4.22.22, 4.22.24 and 4.22.25 checked), and OLM restores hand-removed aggregation labels within about three minutes. So a new SecuredCluster on 4.22 needs the labels stripped just before it is created (4.11a); done on the SE staging cluster 2026-12-14. Open until an OpenShift 4.22 release carries the field and the 4.22 clusters can use an OLMConfig `roleAggregation` setting. OpenShift 5.0 is not a target, so the chart support for it (oac-apps #422, closed, proven on the andalusia test cluster) is parked in MOC-issues #937. Red Hat named no fixed version as of 2026-12-14 | |
| Separation of duties for exceptions and approvals | AC-5 | [OPERATIONS.md](OPERATIONS.md), [PATCHING.md](PATCHING.md) 4 | Needs real user accounts, not shared admin ones | |

## Generated from the sources

<!-- GENERATED:BEGIN -->
### Compliance Operator rules disabled or tuned in tailored profiles

Source: `values/<cluster>/{local-cluster,hosted-clusters}/compliance-operator.yaml` in oac-apps. Rules are grouped by rationale; the same rationale on several profiles is one row.

#### compliant-dev-infra/hosted-clusters

| Kind | Rules or variables | Why |
| --- | --- | --- |
| disabled | `api-server-admission-control-plugin-namespacelifecycle`, `api-server-admission-control-plugin-noderestriction`, `api-server-admission-control-plugin-scc`, `api-server-admission-control-plugin-service-account` and 16 more | Hosted control plane: the kube-apiserver runs on the hub, and its configuration is not visible in the cluster. Checked on the hub (kas-config and the kube-apiserver deployment in clusters-<cluster>, 2026-10-22): admission plugins NamespaceLifecycle, NodeRestriction, ServiceAccount and the SCC plugins enabled; authorization-mode includes RBAC and Node; serving on 0.0.0.0:6443 with its own certificate and key; client… |
| disabled | `api-server-audit-log-path`, `openshift-api-server-audit-log-path` | Hosted control plane: the API servers run on the hub. Checked there (2026-10-22): kube-apiserver writes /var/log/kube-apiserver/audit.log and openshift-apiserver /var/log/openshift-apiserver/audit.log. |
| disabled | `api-server-audit-log-maxbackup`, `api-server-audit-log-maxsize`, `ocp-api-server-audit-log-maxbackup`, `ocp-api-server-audit-log-maxsize` | Hosted control plane: HyperShift runs kube-apiserver and openshift-apiserver with audit-log-maxbackup 1 and audit-log-maxsize 10 (kas-config and openshift-apiserver ConfigMaps in clusters-<cluster>, checked 2026-10-23), so the hub's disk holds at most 20 MB of each. The record is the hub's LokiStack: the hub's forwarder reads the API servers' audit-logs sidecars with AtLeastOnce delivery (buffered on disk while Loki… |
| disabled | `idp-is-configured` | Hosted control plane: the OAuth server runs on the hub and takes its identity providers from HostedCluster.spec.configuration.oauth, which HyperShift does not copy to the cluster's oauth/cluster object the rule reads. Checked on the hub (2026-10-23): HostedCluster compliant-dev-workload0 has the mocsso OpenID provider (MOC Keycloak), and kubeadmin-removed passes in the cluster. |
| disabled | `controller-insecure-port-disabled`, `controller-secure-port`, `controller-service-account-ca`, `controller-service-account-private-key` and 1 more | Hosted control plane: the kube-controller-manager runs on the hub. Checked there (2026-10-22): service-account private key and root CA set, use-service-account-credentials true, secure port 10257, no insecure port. |
| disabled | `etcd-auto-tls`, `etcd-cert-file`, `etcd-client-cert-auth`, `etcd-key-file` and 4 more | Hosted control plane: etcd runs on the hub. Checked there (2026-10-22): server and peer certificates and keys set, client-cert-auth and peer-client-cert-auth true, auto-tls and peer-auto-tls off. |
| disabled | `kubelet-configure-tls-cert`, `kubelet-configure-tls-key`, `kubelet-disable-readonly-port` | Reads kubelet configuration objects a hosted cluster does not have. The workers' kubelet.conf matches the hub's masters, which pass (serverTLSBootstrap and rotateCertificates true), and no read-only port is listening (checked 2026-10-22). |
| variable | `sccs-with-allowed-capabilities-regex` | The stock list of SCCs allowed to grant capabilities, plus kubevirt-controller, which OpenShift Virtualization creates and owns (SYS_NICE and NET_BIND_SERVICE, for its virt-controller and VM launcher pods); its operator would revert an edit. Only on clusters with OpenShift Virtualization; tests/verify.sh T-11 lists it as a known exception (compliant-dev-workload0, 2026-11-20). The nvidia-* SCCs (nine, all capabiliti… |
| disabled | `oauth-or-oauthclient-inactivity-timeout`, `oauth-or-oauthclient-token-maxage` | Hosted control plane: the OAuth server runs on the hub and takes its token settings from HostedCluster.spec.configuration.oauth.tokenConfig, which HyperShift does not copy to the cluster's oauth/cluster object the rule reads. Checked on the hub (2026-10-23): HostedCluster compliant-dev-workload0 and the running OAuth server's config (the oauth-openshift ConfigMap in clusters-<cluster>) have accessTokenInactivityTime… |
| disabled | `default-ingress-ca-replaced` | The rule takes a trusted CA bundle in proxy/cluster (spec.trustedCA) as the sign that the default ingress certificate was replaced. Every hosted cluster on this hub replaces it with a Let's Encrypt wildcard certificate (cluster-certificates, cert-manager DNS-01), which chains to a public root already in the system trust, so no custom bundle is needed. Checked on nist-dev-workload0 (2026-10-23): the IngressController… |
| disabled | `fips-mode-enabled-on-all-nodes` | Reads MachineConfigs, which a hosted cluster does not have. HostedCluster.spec.fips is true (hub-wide hosted-cluster values), and rhcos4-moderate enable-fips-mode passes on every worker. |
| disabled | `audit-error-alert-exists` | The API servers run on the hub, and their metrics are scraped there (user workload monitoring), not in the cluster. The AuditLogError alert is on the hub, in clusters-<cluster> (hosted-cluster chart, auditErrorAlert). |
| variable | `daemonset-limit-namespaces-exempt-regex`, `deployment-limit-namespaces-exempt-regex` | Every Deployment and DaemonSet without requests or limits belongs to an operator or add-on that owns its spec and would revert an edit: cert-manager, External Secrets and MetalLB (Red Hat operators), the ACM add-ons, which the hub deploys (listed 2026-10-23), Portworx (Pure's operator owns the CSI pods; exempt on the hub too, 2026-11-20), the NVIDIA GPU Operator (its ClusterPolicy owns every DaemonSet in nvidia-gpu-… |

#### compliant-dev-infra/local-cluster

| Kind | Rules or variables | Why |
| --- | --- | --- |
| disabled | `openshift-api-server-audit-log-path` | Scanner false positive, OCPBUGS-126610: the content checks the kube-apiserver ConfigMap for the openshift-apiserver path. The real openshift-apiserver audit-log-path is set (/var/log/openshift-apiserver/audit.log, checked 2026-10-19) and is verified directly by tests/verify.sh T-03. Re-enable when fixed content ships. |
| variable | `sccs-with-allowed-capabilities-regex` | The stock list of SCCs allowed to grant capabilities, plus pipelines-scc. OpenShift Pipelines' operator creates and reconciles pipelines-scc, a copy of anyuid plus SETFCAP for its image-build tasks, bound to the pipeline ServiceAccount in each namespace; it is not privileged and has no host access, and its operator would revert an edit (recorded in oac-eldritch-things PRIVILEGED-WORKLOADS.md #10; tests/verify.sh T-1… |
| disabled | `audit-log-forwarding-uses-tls` | Scanner false positive: the rule lists the url of each ClusterLogForwarder output and fails when none is https or tls. The hub's only output (openshift-logging/audit) is of type lokiStack, which has no url field: it sends to the LokiStack gateway in the cluster over https, verifying the gateway with the service CA (checked 2026-10-23). audit-log-forwarding-enabled passes. |
| disabled | `default-ingress-ca-replaced` | The rule takes a trusted CA bundle in proxy/cluster (spec.trustedCA) as the sign that the default ingress certificate was replaced. The hub replaces it with a Let's Encrypt wildcard certificate (cluster-certificates, cert-manager DNS-01, oac-apps #184), which chains to a public root already in the system trust, so no custom bundle is needed. Setting one only to satisfy the rule would restart every operator that cons… |
| disabled | `route-ip-whitelist` | The rule wants an IP allowlist annotation on every route. The hub's ingress is instead limited by the network: its names (console, API, apps routes) resolve to private addresses, also through public DNS (8.8.8.8 and 1.1.1.1, checked 2026-10-26), so it is not reachable from the internet. Not verified: which networks inside MOC can route to the ingress address. This tailoring assumes only the VPN and the hub's own clu… |
| variable | `daemonset-limit-namespaces-exempt-regex`, `deployment-limit-namespaces-exempt-regex`, `statefulset-limit-namespaces-exempt-regex` | Every Deployment, DaemonSet and StatefulSet without requests or limits in these namespaces belongs to an operator that owns its spec and would revert an edit (listed on nist-dev-infra 2026-10-24): ACM and its hub, agent and observability (MultiClusterHub, ClusterManager, Klusterlet, MultiClusterObservability), multicluster-engine with HyperShift, Hive and the agent install service, and HyperShift's hosted control pl… |

#### se-prod-hub/hosted-clusters

| Kind | Rules or variables | Why |
| --- | --- | --- |
| disabled | `api-server-admission-control-plugin-namespacelifecycle`, `api-server-admission-control-plugin-noderestriction`, `api-server-admission-control-plugin-scc`, `api-server-admission-control-plugin-service-account` and 16 more | Hosted control plane: the kube-apiserver runs on the hub, and its configuration is not visible in the cluster. To verify: check kas-config and the kube-apiserver deployment in clusters-<cluster> for admission plugins, authorization-mode, bind-address, TLS certs, etcd certs, kubelet certs, service-account settings, min-request-timeout, and encryption provider. To be verified on se-prod-hub's first hosted cluster. |
| disabled | `api-server-audit-log-path`, `openshift-api-server-audit-log-path` | Hosted control plane: the API servers run on the hub. To verify: check that kube-apiserver writes /var/log/kube-apiserver/audit.log and openshift-apiserver writes /var/log/openshift-apiserver/audit.log. To be verified on se-prod-hub's first hosted cluster. |
| disabled | `api-server-audit-log-maxbackup`, `api-server-audit-log-maxsize`, `ocp-api-server-audit-log-maxbackup`, `ocp-api-server-audit-log-maxsize` | Hosted control plane: HyperShift runs kube-apiserver and openshift-apiserver with audit-log-maxbackup 1 and audit-log-maxsize 10 (kas-config and openshift-apiserver ConfigMaps in clusters-<cluster>), so the hub's disk holds at most 20 MB of each. The record is the hub's LokiStack: the hub's forwarder reads the API servers' audit-logs sidecars with AtLeastOnce delivery (buffered on disk while Loki is unreachable) and… |
| disabled | `idp-is-configured` | Hosted control plane: the OAuth server runs on the hub and takes its identity providers from HostedCluster.spec.configuration.oauth, which HyperShift does not copy to the cluster's oauth/cluster object the rule reads. To verify: check that the HostedCluster has the expected OpenID provider and kubeadmin-removed passes in the cluster. To be verified on se-prod-hub's first hosted cluster. |
| disabled | `controller-insecure-port-disabled`, `controller-secure-port`, `controller-service-account-ca`, `controller-service-account-private-key` and 1 more | Hosted control plane: the kube-controller-manager runs on the hub. To verify: check service-account private key and root CA set, use-service-account-credentials true, secure port 10257, no insecure port. To be verified on se-prod-hub's first hosted cluster. |
| disabled | `etcd-auto-tls`, `etcd-cert-file`, `etcd-client-cert-auth`, `etcd-key-file` and 4 more | Hosted control plane: etcd runs on the hub. To verify: check server and peer certificates and keys set, client-cert-auth and peer-client-cert-auth true, auto-tls and peer-auto-tls off. To be verified on se-prod-hub's first hosted cluster. |
| disabled | `kubelet-configure-tls-cert`, `kubelet-configure-tls-key`, `kubelet-disable-readonly-port` | Reads kubelet configuration objects a hosted cluster does not have. To verify: check that workers' kubelet.conf has serverTLSBootstrap and rotateCertificates true, and no read-only port (10255) is listening. To be verified on se-prod-hub's first hosted cluster. |
| variable | `sccs-with-allowed-capabilities-regex` | The stock list of SCCs allowed to grant capabilities, plus kubevirt-controller, which OpenShift Virtualization creates and owns (SYS_NICE and NET_BIND_SERVICE, for its virt-controller and VM launcher pods); its operator would revert an edit. Only on clusters with OpenShift Virtualization; tests/verify.sh T-11 lists it as a known exception. The nvidia-* SCCs (nine, all capabilities) are created and reconciled by the… |
| disabled | `oauth-or-oauthclient-inactivity-timeout`, `oauth-or-oauthclient-token-maxage` | Hosted control plane: the OAuth server runs on the hub and takes its token settings from HostedCluster.spec.configuration.oauth.tokenConfig, which HyperShift does not copy to the cluster's oauth/cluster object the rule reads. To verify: check that the HostedCluster and the running OAuth server's config (oauth-openshift ConfigMap in clusters-<cluster>) have accessTokenInactivityTimeout 10m and accessTokenMaxAgeSecond… |
| disabled | `default-ingress-ca-replaced` | The rule takes a trusted CA bundle in proxy/cluster (spec.trustedCA) as the sign that the default ingress certificate was replaced. Every hosted cluster on this hub replaces it with a Let's Encrypt wildcard certificate (cluster-certificates, cert-manager DNS-01), which chains to a public root already in the system trust, so no custom bundle is needed. To verify: check that the IngressController's default certificate… |
| disabled | `fips-mode-enabled-on-all-nodes` | Reads MachineConfigs, which a hosted cluster does not have. HostedCluster.spec.fips is true (hub-wide hosted-cluster values), and rhcos4-moderate enable-fips-mode passes on every worker. |
| disabled | `audit-error-alert-exists` | The API servers run on the hub, and their metrics are scraped there (user workload monitoring), not in the cluster. The AuditLogError alert is on the hub, in clusters-<cluster> (hosted-cluster chart, auditErrorAlert). |
| variable | `daemonset-limit-namespaces-exempt-regex`, `deployment-limit-namespaces-exempt-regex` | Every Deployment and DaemonSet without requests or limits belongs to an operator or add-on that owns its spec and would revert an edit: cert-manager, External Secrets and MetalLB (Red Hat operators), the ACM add-ons (hub-deployed), Portworx (Pure's operator owns the CSI pods), the NVIDIA GPU Operator (ClusterPolicy owns every DaemonSet in nvidia-gpu-operator), and patch-operator (kube-rbac-proxy sidecar has no CPU l… |

#### se-prod-hub/local-cluster

| Kind | Rules or variables | Why |
| --- | --- | --- |
| disabled | `openshift-api-server-audit-log-path` | Scanner false positive, OCPBUGS-126610: the content checks the kube-apiserver ConfigMap for the openshift-apiserver path. Re-enable when fixed content ships. |
| disabled | `openshift-api-server-audit-log-path` | Scanner false positive, OCPBUGS-126610. |
| disabled | `audit-log-forwarding-uses-tls` | Scanner false positive: the hub's only output is of type lokiStack, which has no url field: it sends to the LokiStack gateway over https. |
| disabled | `default-ingress-ca-replaced` | The rule takes a trusted CA bundle in proxy/cluster (spec.trustedCA) as the sign that the default ingress certificate was replaced. The hub replaces it with a Let's Encrypt wildcard certificate (cluster-certificates, cert-manager DNS-01), which chains to a public root already in the system trust, so no custom bundle is needed. |
| disabled | `route-ip-whitelist` | The rule wants an IP allowlist annotation on every route. The hub's ingress is limited by the network instead: its names resolve to private addresses, and the cluster is on a dedicated VLAN that MOC relies on for isolation (confirmed by naved001, 2026-12-07). The names do not resolve through public resolvers at all (dig @8.8.8.8, 2026-12-07). If that stops holding, re-enable the rule and add per-route allowlists wit… |
| variable | `daemonset-limit-namespaces-exempt-regex`, `deployment-limit-namespaces-exempt-regex`, `statefulset-limit-namespaces-exempt-regex` | Every Deployment, DaemonSet and StatefulSet without requests or limits in these namespaces belongs to an operator that owns its spec and would revert an edit: ACM and its hub, agent and observability, multicluster-engine with HyperShift, Hive and the agent install service, and HyperShift's hosted control planes (clusters-*, which set requests but not limits by design); cert-manager, External Secrets, external-dns, M… |

### Accepted-gap lists read by `verify.sh`

| List | Test | Entries |
| --- | --- | --- |
| [`tests/operator-fips-accepted.txt`](tests/operator-fips-accepted.txt) | T-18 | 5 |
| [`tests/networkpolicy-default-deny-accepted.txt`](tests/networkpolicy-default-deny-accepted.txt) | T-25 | 22 |
| [`tests/monitoring-accepted.txt`](tests/monitoring-accepted.txt) | T-27 | 9 |
| [`tests/prometheusrule-accepted.txt`](tests/prometheusrule-accepted.txt) | T-28 | 1 |

Each entry is `name reason`; open the file for the reasons.

### Privileged workloads

10 documented in [PRIVILEGED-WORKLOADS.md](PRIVILEGED-WORKLOADS.md), each with its compensating controls:

- `nfs-tls/tlshd` (DaemonSet) (us): privileged, hostNetwork
- `nfs-tls` image builds (us): privileged build pods (buildah)
- `etcd-backup` (CronJob) (us): privileged, hostNetwork, hostPID, root, host `/`
- `openshift-file-integrity/aide-all-nodes` (us (Red Hat operator)): privileged, root, host `/`
- `stackrox/collector` (Red Hat (ACS)): privileged, root, host `/`, `/proc`, `/etc`, `/dev`
- NVIDIA GPU Operator (14 DaemonSets) (NVIDIA): privileged, root, host `/`; driver/toolkit/MIG also hostPID; MIG hostIPC
- `portworx/px-pure-csi-node` (Pure/Portworx): privileged, hostNetwork, hostPID, host `/`, `/dev`, `/etc/iscsi`
- `portworx-operator` ServiceAccount (Pure/Portworx): **cluster-wide `*` on every resource**
- `rhacs-operator-controller-manager` ServiceAccount (Red Hat (ACS)): **cluster-wide `*` on every resource**
- OpenShift Pipelines `pipeline` ServiceAccount (every namespace) (Red Hat): SCC `pipelines-scc`: root (`RunAsAny`), capability `SETFCAP`

<!-- GENERATED:END -->
