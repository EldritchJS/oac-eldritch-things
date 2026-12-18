# Step by step: a compliant VM-backed hosted cluster

> **Scope: compliant builds only.** This is for a compliant hub or cluster:
> FIPS, root disks encrypted over Tang, storage over TLS only, node hardening,
> and the compliance stack with its scans and `verify.sh`. It does not describe a
> standard hub or cluster. Steps that differ for one, such as leaving out the
> compliance marker or encryption, are not covered, and following these steps
> will turn the compliance parts on. (The one place this document departs from
> that list is the workers' disk encryption, step 5.)

The long version of Part D of BUILD-CHECKLIST.md (`oac-infra/compliance/docs/BUILD-CHECKLIST.md`): a hosted
cluster whose workers are **KubeVirt VMs** running on another cluster, the
**hypervisor**, instead of bare-metal nodes. `andalusia` is the example: its
control plane is on `compliant-dev-infra`, its workers are VMs on
`compliant-dev-workload0`, and one pool of them gets H100s passed through. This
document covers only what differs from
[STEPS-HOSTED-CLUSTER.md](STEPS-HOSTED-CLUSTER.md), and sends you back to it for
the rest. One step is one action in one place. Each says **Where**, **Do** and
**Done when**. The reasons are in
HUB-AND-CLUSTER-RUNBOOK.md (`oac-infra/compliance/docs/HUB-AND-CLUSTER-RUNBOOK.md`) sections 6.7, 7 and the
KubeVirt section after it, and the failure stories in its section 9.

**This has not been followed cold.** It was written from the runbook, andalusia's
real values and the repos on 2026-12-18. andalusia was built once on this
design and rebuilt once (2026-12-15); nobody has built a second VM-backed
cluster from a document.

## What is different from a bare-metal hosted cluster

| | Bare-metal hosted cluster | VM-backed hosted cluster |
|---|---|---|
| Workers | servers, booted from the hub's discovery ISO, wiped, approved as Agents | VMs the hypervisor creates; **nothing to wipe, boot or approve** |
| Hardware requests | switch ports, `00hosts.yaml`, hardware record | **none** |
| Where the nodes live | the cluster's own servers | on a **hypervisor cluster**, which must be ready first |
| Pool values | `agentLabelSelector` | `platform.kubevirt`, and per pool `cpu`, `memory`, `disk`, optional `hostDevices` |
| Ingress address | from the hub's pool | from the **hypervisor's** MetalLB pool |
| Worker disk encryption | LUKS over Tang, from the hub's `rootDiskEncryption` | **none in the guest**: the FlashBlade encrypts at rest |
| Storage in the cluster | Portworx and nfs-tls | usually none |

## Before step 1

- The checklist's "Set up once" block. `<hub>` is the hub, `<hyp>` the
  hypervisor, `<cluster>` the new cluster. Also `HYP=$KUBE_PATH/kubeadmin-<hyp>`.
- **The hub passes `verify.sh`**, as in STEPS-HOSTED-CLUSTER.md "Before step 1".
- **A hypervisor cluster exists and is compliant.** It is a hosted workload
  cluster of the hub with OpenShift Virtualization, built with
  STEPS-HOSTED-CLUSTER.md (for `compliant-dev-workload0` the nodes are SD665s
  with H100s and SD530 general workers). If the VMs will hold GPUs, the
  hypervisor also needs the GPU passthrough set up: runbook section 7.
- **The hypervisor has room.** A GPU VM with 1Gi hugepages needs them reserved
  on the hypervisor's nodes at boot (`91-hugepages-1g`, 136Gi on each
  SD665). Check what is free before choosing sizes:

```
KUBECONFIG=$HYP oc get nodes -o custom-columns=NAME:.metadata.name,HUGE:.status.allocatable.hugepages-1Gi,GPU:.status.allocatable.nvidia\\.com/GH100_H100_SXM5_80GB
KUBECONFIG=$HYP oc get vmi -A
```

**Done when:** all of that is true.

## Part 1. Decide and request

### Step 1. Decide the cluster

**Where:** a tracking issue in `CCI-MOC/MOC-issues`.

**Do:** write down:

- **The name, and the hypervisor** it runs on.
- **The pools.** **Always include a pool with no GPUs that stays up** (andalusia's
  `cpu` pool: 16 vCPUs, 32Gi, pinned to the hypervisor's general workers).
  Without it the whole cluster stops whenever the GPU VM is stopped: no scans,
  no file integrity, no audit forwarding, and every Argo application for it
  reads `Unknown` (MOC-issues #871). For a GPU pool: vCPUs, memory, disk size,
  how many GPUs (andalusia: 64 vCPUs, 128Gi, 300Gi disk, 4 H100s), and whether it
  starts at **0 replicas**. A GPU pool costs money while its VM exists.
- **Three networks that must not overlap the hypervisor's:** the cluster
  network, the service network, and the machine network (the hypervisor's pod
  network, **10.132.0.0/14 on compliant-dev-workload0**, which the chart does not
  default for you: andalusia sets it explicitly, and moves its own cluster network
  to 10.140.0.0/14 and its service network to 172.33.0.0/16 so neither overlaps).
- **Two addresses.** The **API address** comes from the **hub's** pool. The
  **ingress address** comes from the **hypervisor's** MetalLB pool (they are
  different clusters). Both must be free; check the network record in oac-apps
  the hub's and the hypervisor's `metallb.yaml` and `hcp-config.yaml` and every
  hosted cluster's `services.APIServer.ipAddress` and `ingress.ipAddress`. The
  document `docs/network-inventory-and-configuration.md` in oac-apps does not list
  them.
- The OpenShift release (channel and image).

**Done when:** each has an answer in the issue.

### Step 2. Open the requests

**Where:** one PR in each repo, reviewers named, linked from the issue.

| # | What | Repo | Done when |
|---|---|---|---|
| 2a | A Keycloak client: redirect URI is the HostedCluster's `oauthCallbackURLTemplate` with `mocsso`. There is no sibling in `moc-keycloak` to copy, and the template exists only once the HostedCluster does, so this may have to wait until step 7 | `moc-keycloak` | merged, and its secret is at `cluster/<hub>/hostedcluster/<cluster>/keycloak-oidc`, property `client_secret` |
| 2b | The cluster's `eso-<cluster>` and `cert-manager-<cluster>` roles and its OIDC issuer: two edits, a `merge(local.openshift_oidc_cluster_defaults, {...})` entry in `main.tf` and a `cluster_subdomain`, `zone_name` and policy entry in `cert-manager-policies.tf`. The default ESO secret prefixes apply, as for andalusia | `moc-aws` | open, **not merged** until step 9 |

There is **no switch, `oac-infra` or hardware-record request**: the nodes are VMs.

**Done when:** both PRs are open.

## Part 2. The hypervisor's side

### Step 3. Check the hub can reach the hypervisor

**Where:** the hub.

**Do:** the hub must list the hypervisor in its `hcp-config` values
(`values/<hub>/local-cluster/hcp-config.yaml`, `hypervisorClusters`, with an
`awsSecretKey` for the hypervisor's kubeconfig in Secrets Manager). If it is
already there for another VM cluster, nothing to add. Check:

```
KUBECONFIG=$HUB oc -n clusters get secret <hyp>-kubeconfig
```

**Done when:** the secret exists. If not, this is the first VM cluster on that
hypervisor: add the entry to `hcp-config.yaml` in the same oac-apps PR as step 5.

### Step 4. Add the cluster on the hypervisor

**Where:** `CCI-MOC/oac-apps`, `values/<hub>/<hyp>/`. Same PR as step 5 or its own.

**Do 4a:** in `hypervisor-cluster.yaml`, add the cluster under `hostedClusters`:

```yaml
hostedClusters:
  - andalusia
  - <cluster>
```

**Do 4b:** in the hypervisor's `metallb.yaml`, add the cluster's ingress pool,
pinned to the one address from step 1, **for its namespace only**:

```yaml
addressPools:
  - name: <cluster>-ingress
    addresses:
      - <ingress address>/32
    serviceAllocation:
      namespaces:
        - clusters-<cluster>
```

The hypervisor's own router keeps its own pool.

**Done when:** the PR is open and its checks pass. After the VM cluster exists,
its namespace `clusters-<cluster>` on the hypervisor needs a quota and a
NetworkPolicy (step 12).

### Step 5. Write the cluster's values

**Where:** `hosted-clusters/<hub>/<cluster>/values.yaml` in `CCI-MOC/oac-apps`.
Copy `hosted-clusters/compliant-dev-infra/andalusia/values.yaml`, **read its
comments, they carry the reasons**, and change what differs. Keep the PR open
and **not merged** until step 6.

**Do:** the parts that matter, from andalusia:

```yaml
clusterName: <cluster>
release:
  channel: stable-4.22
  image: quay.io/openshift-release-dev/ocp-release:<version>-multi
platform:
  type: KubeVirt
  kubevirt:
    infraKubeConfigSecretName: <hyp>-kubeconfig     # from step 3
oauth:
  mocsso:
    enabled: true
services:
  APIServer:
    ipAddress: <API address>                          # from the HUB's pool, pinned
ingress:
  ipAddress: <ingress address>                        # from the HYPERVISOR's pool
dns:
  enabled: true
  autoGenerate: true
networking:
  clusterNetwork:
    - cidr: <cluster network>
  machineNetwork:
    - cidr: <hypervisor pod network>                  # explicit: the chart has no default
  serviceNetwork:
    - cidr: <service network>
nodePools:
  - name: cpu                                         # always keep one of these
    replicas: 1
    cpu: 16
    memory: 32Gi
    nodeSelector:
      massopen.cloud/general-purpose: "true"          # pins to the hypervisor's general workers
    nodeLabels:
      massopen.cloud/general-purpose: "true"
    evictionStrategy: None
    disk:                                             # required: the chart fails without it
      size: 120Gi
      storageClass: pure-fb-nfsv4
  - name: gpu                                         # only if the cluster gets GPUs
    replicas: 0                                       # scale up in git when needed
    cpu: 64
    memory: 128Gi
    hugepages: 1Gi
    evictionStrategy: None
    disk:
      size: 300Gi
      storageClass: pure-fb-nfsv4
    hostDevices:
      - deviceName: nvidia.com/GH100_H100_SXM5_80GB
        count: 4
    rollingUpdate:
      maxSurge: 0
      maxUnavailable: 1
    nodeDrainTimeout: 10m
```

The reasons, so nobody "tidies" them away:

- **The API address is pinned.** Without it the VM's API hostname falls through to
  the hub router's wildcard, which does not serve :6443, and no node ever joins.
- **`evictionStrategy: None`.** A GPU VM cannot live-migrate, and with
  HyperShift's default a hypervisor drain waits forever on CAPK. With `None` the
  drain shuts the VM down and KubeVirt restarts it on the other node (the
  Machine may then show Failed: the row in runbook section 9.1). Leave `autoRepair` off.
- **`hugepages: 1Gi` on a GPU pool.** Without them a large VM with passed-through
  GPUs starts in about 19 s, outlasting virt-handler's timeout, and hot-plug
  fails. With them it starts in 5 to 7 s.
- **`maxSurge: 0` on the GPU pool.** A replacement VM cannot start while the old
  one holds the GPUs.
- **Scaling the GPU pool is a git change.** Halting the VM by hand does not
  survive: a template change makes HyperShift replace it, and the replacement
  holds the GPUs until somebody notices (MOC-issues #871).
- **A GPU VM over 63 vCPUs needs `maxHotplugRatio: 1`** on the hypervisor's
  HyperConverged (runbook 7, item 2), or QEMU refuses it GPUs.

**Worker disk encryption: not in the guest.** The chart's `rootDiskEncryption`
applies to Agent pools only; a VM's disk is a file on the hypervisor's
FlashBlade class (NFS over TLS), encrypted at rest by the FlashBlade (CMVP
#5000), and the guest does not encrypt it. **This departs from the root
encryption the bare-metal clusters have, and there is no entry for it in
`EXCEPTIONS.md`.** Record it there, or decide it is not needed, before this is
presented as a compliant cluster. The repo marks CMVP #5000 as **assumed**
to cover the FlashBlade's controllers (`PLAN.md`, `tests/operator-fips-inventory.md`),
so say so in the entry; at-rest encryption itself is confirmed enabled, AES-256-XTS
(ops-issues #1742). Not checked: whether the authorizing official has accepted this.

**Done when:** the PR is open and its checks pass.

### Step 6. Write the per-cluster component values

**Where:** the same PR, `values/<hub>/<cluster>/`.

**Do:** andalusia has nine files: `cert-manager`, `cluster-certificates`,
`compliance-operator`, `external-secrets`, `namespace-guardrails-app`,
`nfd-operator`, `nvidia-gpu-operator`, `platform-hardening` and `rhacs`.
Copy them and change names, role ARNs (`eso-<cluster>`, `cert-manager-<cluster>`),
`clusterDomain`, and `securedCluster.clusterName`. The rules:

- **`namespace-guardrails-app.yaml` needs `metallb-system: null`** (andalusia's lines
  12-15), or the shared guardrails apply a quota to a namespace the cluster does
  not have and the sync fails in its first wave. It also needs entries for
  `<cluster>`, `open-cluster-management-<cluster>`, `nvidia-gpu-operator` and
  `openshift-nfd`: rename andalusia's.
- **Do the hub-side lists in this PR too** (STEPS-HOSTED-CLUSTER.md step 13.3), not
  after the cluster exists: the cluster's Argo apps and its audit forwarding need
  them. For andalusia they are `audit-logging.yaml`, `etcd-backup.yaml` and
  `namespace-guardrails-app.yaml` (entries `<cluster>`, `klusterlet-<cluster>` and
  `clusters-<cluster>`); it is **not** in `platform-hardening.yaml`'s
  `routeAnnotations.rateLimit.clusters` or `ipAllowlists.vpn.clusters`, so those
  two are not needed for a VM cluster (not checked beyond andalusia).
- **No Portworx and no nfs-tls.** The cluster has no storage of its own to
  encrypt over TLS; nfs-tls goes only to Portworx clusters.
- **`nvidia-gpu-operator` and `nfd-operator` only if the cluster has GPUs.** The
  GPU Operator here runs in **container mode** (`sandboxWorkloads` off): inside
  the VM the GPUs go to pods, the driver is built in the guest. That is the
  opposite of the hypervisor's `vm-passthrough`. The file's existence puts the
  cluster in `compliance-gpu-clusters`. Do **not** add the `feature-gpu` label:
  that placement also installs RHOAI, serverless, service mesh and Kueue.
  `nfd-operator.yaml` `enableTaints` is **true** only because the `cpu` pool gives
  platform pods somewhere to go; with a GPU-only cluster it must be false.
- **Its own compliance values**, or the scan fails `banner-or-login-template-set`,
  `openshift-motd-exists` and `resource-requests-quota`: the use notice
  (`platform-hardening`), guardrails for its namespaces, quotas for
  `nvidia-gpu-operator` and `openshift-nfd`, and `external-secrets`.
- Compliance values the hub applies to every hosted cluster live in
  `values/<hub>/hosted-clusters/`; see STEPS-HOSTED-CLUSTER.md step 13.

**Done when:** the PR checks pass.

## Part 3. Build it

### Step 7. Merge, and watch the VMs start

**Where:** the oac-apps PR from steps 4 to 6. Then the hub and the hypervisor.

**Do:** merge it. Argo creates the HostedCluster and its pools. Watch both sides:

```
KUBECONFIG=$HUB oc -n clusters get hostedcluster,nodepool
KUBECONFIG=$HYP oc -n clusters-<cluster> get vm,vmi,svc
```

**Done when:** the HostedCluster is Available and the `cpu` pool has its node
(about an hour). If the ingress Service stays `<pending>` with `AllocationFailed:
no available IPs`, the address is taken: runbook 6.7 step 2.

### Step 8. The kubeconfig, a first check, and the OIDC keys

**Where:** your shell.

**Do:** exactly as STEPS-HOSTED-CLUSTER.md steps 10 and 12: extract
`<cluster>-admin-kubeconfig` into a temp file, check `oc get nodes`, then upload
the OIDC keys with `setup-oidc.sh -f -n`. **Do the OIDC upload as soon as the API
answers**, before external-secrets and cert-manager start failing. There is no
per-node check (step 11 there): the VMs have no storage NIC, and the default
route and `br-storage` checks do not apply.

**Done when:** the node is Ready and the issuer prints.

### Step 9. Merge the moc-aws PR

**Where:** the `moc-aws` PR from step 2b. **Do:** merge it, once the OIDC keys are
up, and have it applied. **Done when:** `clustersecretstore` and `clusterissuer`
are Valid and Ready and the ingress certificate is Ready (as STEPS-HOSTED-CLUSTER.md
step 12).

### Step 10. Check SSO

**Where:** your shell.

**Do:** SSO needs only the Keycloak client and `oauth.mocsso.enabled: true`.
HyperShift removes kubeadmin once oauth-openshift is up.

```
curl -sk -o /dev/null -D - "https://oauth-<cluster>.<hcp-int domain>/oauth/authorize?client_id=openshift-cli-client&response_type=code&code_challenge=<any valid S256>&code_challenge_method=S256&redirect_uri=http%3A%2F%2F127.0.0.1%3A1%2Fcallback" | grep -i ^location
```

**Done when:** the redirect goes to `sso.massopen.cloud`, not to `/login`. A
`/login` redirect means the OAuth server has **no identity provider**, which
shows the stock username and password form and cannot work. The cause on
2026-12-17 was a cluster with no running worker (below).

## Part 4. GPUs, compliance, and living with it

### Step 11. Bring up the GPU pool, when it is needed

**Where:** `hosted-clusters/<hub>/<cluster>/values.yaml`, a PR.

**Do:** change the GPU pool's `replicas` from 0 to 1 and merge. **This claims real
GPUs and costs money.** When the VM is up, about ten minutes after the guest
boots:

```
KUBECONFIG=$W0 oc get nodes -o custom-columns=NAME:.metadata.name,GPU:.status.allocatable.nvidia\\.com/gpu
```

Then `HUB_KUBECONFIG=$HUB KUBECONFIG=$HYP CLUSTER=<cluster> POOL=gpu compliance/vms/gpu/test-gpu-hosted-cluster.sh`
checks the hub, the VM holding its GPUs, the guest and its ingress. **Expect WARNs
on andalusia and treat them as normal:** its ingress check looks for a
NodePortService and a wildcard route on the hypervisor (the cluster uses a
LoadBalancer), and it warns that `qosClass` is not Guaranteed (needs the static
CPU manager, oac-apps #268).

**Done when:** the node advertises all its GPUs and the test passes. Scale back
to 0 in git when done. **Do not** use `virtctl stop`, and scale to 0 rather than
halting: a halt held only in cluster state is lost at the next template change.

### Step 12. The hypervisor's namespace, ACS, and the scan

**Where:** the hypervisor, then your shell.

**Do:**

1. **On the hypervisor**, `clusters-<cluster>` is created by the
   `hostedClusters` entry from step 4 and needs a **quota only**: HyperShift's
   virt-launcher NetworkPolicy is already there. Add
   `guardrails.clusters-<cluster>.quota` to the hypervisor's
   `values/<hub>/<hyp>/namespace-guardrails-app.yaml`, copying
   `clusters-andalusia` (pods 20, pvc 50, requests.storage 4Ti, services 5,
   nodeports 4, loadbalancers 2). It needs `services.loadbalancers` of at least 1
   and `services.nodeports` of at least 2 for the mirrored router Service, and
   room for two launchers during a Replace roll. The hub has its own separate
   `clusters-<cluster>` entry (step 12.2). The route annotations on its
   `default-ingress-passthrough` route come from the ACM policy by themselves.
2. **ACS, scan, verify, baseline:** exactly STEPS-HOSTED-CLUSTER.md steps 13
   (hub-side lists), 14 and 15. The expected failing rules are the hosted
   cluster's two.
3. **After every restart of a VM cluster, re-initialise AIDE** in the guest
   (`compliance/tools/aide-reinit.sh`, plan first, then `--apply`, with the guest's kubeconfig): the GPU driver rebuild changes files.
4. **On the hypervisor,** `verify.sh` would fail T-17 (billing) for the VM's GPUs.
   `GPU_CLAIM_ALLOW_NS` is a **regex**, and setting it replaces the default
   (`^clusters-andalusia$`, applied only when it is unset on compliant-dev-workload0).
   For a second VM cluster set `GPU_CLAIM_ALLOW_NS='^clusters-(andalusia|<cluster>)$'`,
   or change the default in `verify.sh` (line 2101), so the VMs WARN instead.

**Done when:** the cluster verifies with the hosted cluster's two expected
rules, and the hypervisor's `verify.sh` has no new FAIL.

### Step 13. What to do when it breaks

These are all things that happened to andalusia:

- **The OAuth form instead of SSO, nodes at 0, every Argo app `Unknown`.** The
  cluster has no worker. Check the VM:
  `KUBECONFIG=$HYP oc -n clusters-<cluster> get vm,vmi`. **If it is `Paused`
  (`PausedIOError`)**, the hypervisor node lost its NFS server for a while
  (2026-12-17: 37 to 45 minutes on the SD530s' storage path, then NFSv4 state
  recovery failed with -22) and QEMU's open disk image is dead. The VM stays
  paused until it is restarted: `virtctl -n clusters-<cluster> restart <vm>`. The
  node rejoins in about two minutes and SSO returns a few minutes later. This is
  why the `cpu` pool and its disk matter: the VM's disk is an NFS file.
- **A drain of a hypervisor node leaves a Machine Failed.** Clear it by hand
  (runbook 9.1, the KubeVirt rows: remove the Machine's `status.failureReason` and
  `failureMessage` on the hub). With `evictionStrategy: None` the VM should restart on its own.
- **A replacement VM will not start,** a rolling update stalls: the GPU pool's
  `maxSurge: 0` is what prevents a deadlock; if the old VM is stuck, delete its
  VMI by hand.
- **After deleting a HostedCluster to rebuild it under the same name:** runbook
  6.7. Delete any LoadBalancer Service left in `clusters-<cluster>` on the
  hypervisor, or the new router's address stays `AllocationFailed`.

## What you have now

A hosted cluster on VMs, signing in through MOC SSO, with its GPU pool at 0 until
someone scales it, registered with ACS, scanned and baselined.

## Parts of this still by hand, and why

- **Steps 1, 4 to 6** are decisions and text in files.
- **Step 2** is other teams' work.
- **Step 5's disk encryption** is a recorded departure that has no exception entry.
- **Step 12.1** (the hypervisor namespace's quota) and 12.4 (the allow-list regex)
  are by hand.
- **Steps 8 and 12.2** reuse the hosted-cluster steps, including `setup-acs.sh`,
  which has not been run on a real cluster.
