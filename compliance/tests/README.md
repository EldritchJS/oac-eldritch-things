# Verification suite

## Any cluster: `cluster-acceptance.sh`

Is a cluster set up properly for containers, VMs and GPUs? Works on a
standalone cluster or a hosted spoke, compliant or not. It finds what the
cluster has (virtualization, GPU nodes, Compliance Operator scans, hosted
control plane) and checks only that.

```sh
export KUBECONFIG=...
./cluster-acceptance.sh                # read-only, free, a few minutes
./cluster-acceptance.sh --functional   # also boots test VMs (free)
./cluster-acceptance.sh --gpu          # also claims GPUs: COSTS MONEY
```

| Level | Checks |
|---|---|
| Read-only | Nodes Ready; one default StorageClass. Compliant clusters: FIPS on every node (T-01), default StorageClass is NFS over TLS. Virtualization: HyperConverged healthy, VM-capable nodes and virt-handler, ReadWriteMany for live migration. GPUs: ClusterPolicy ready, both GPU modes (T-06, T-07), `vfio_iommu_type1` and the IOMMU on passthrough nodes (not `amd_iommu=off`, groups present). GPU VMs (`../lib/gpu-vm-checks.py`): one tenant's GPU VMs per node, no GPU VM with `evictionStrategy` LiveMigrate (its own or the HyperConverged's), every passthrough resource a node advertises permitted on both CRs, no GPU VM on a `containerDisk` (WARN), `sandboxWorkloads` on wherever a node is labelled for VMs. Passthrough nodes compared with what the memory-clearing test ran on (`../vms/gpu/memclear-record.md`: kernel, device, reset method; WARN until the GPU firmware is recorded). Billing (T-17) last |
| `--functional` | `../vms/test-vm.sh`, `test-vm-storage.sh`, `test-vm-migration.sh` in a throwaway project |
| `--gpu` | `test-gpu-pod.sh` (a CUDA sample in a pod) and `../vms/gpu/test-gpu-vm.sh` (CUDA in a VM) |

Results, read-only (2026-10-26): jetty 32 PASS, 0 FAIL, 0 WARN, after
the GPU firmware went into `../vms/gpu/memclear-record.md`; nist-dev-infra
6 PASS, 0 FAIL (no VMs or GPUs there, so those sections skip). Just after a
GPU node returns to container mode the ClusterPolicy can read `notReady`
for a few minutes while its DCGM exporter restarts: rerun, don't chase it.

Earlier, on jetty (2026-10-20): `--functional` passed all three VM tests,
and `--gpu` ran CUDA in a pod and in a VM (about 10 minutes of GPU time).
The billing check then failed only because the VM's project was still
being deleted; the suite now waits for deletion first, which has not yet
been re-run. Not yet run on a hosted spoke. Checks that need a debug pod
report WARN where a spoke does not allow one.

The rest of this page is `verify.sh`, jetty's own regression net, whose
generic checks the acceptance suite reuses.

## jetty: `verify.sh`

*Last result (2026-10-26): 67 PASS / 0 FAIL / 2 WARN, the two below, on
jetty's first install. jetty was reinstalled on 2026-10-28 without the
hardening these tests check, so most of them fail there now. A hub
version is still to write ([BUILD.md](../BUILD.md) Part 1 §7).*

A regression net for `jetty`, covering compliance posture, FIPS, RHACS, and
**both GPU modalities**.

## Why it exists

Hardening this cluster to the 800-171 baseline means applying ~377
MachineConfigs — a rolling reboot of every node, one at a time. The cluster
also serves GPUs in two different modes, on different nodes, with different
drivers. **Run this before and after hardening** so you can prove nothing
broke, rather than hoping.

## Usage

```sh
export KUBECONFIG=/path/to/kubeadmin-jetty    # see ../JETTY.md § Prerequisites
                                              # or any hub, e.g. ~/kubeadmin-compliant-dev-infra (#777)

./verify.sh                  # everything (read-only, ~2 min)
./verify.sh -t t06,t07       # just the GPU checks
./verify.sh -l               # list tests
./verify.sh --save-baseline  # re-record current FAIL counts
```

Exit code is `0` if nothing FAILed. `WARN` and `SKIP` do not fail the run —
they flag things needing a human, not broken things.

### Where it finds its files

By default `verify.sh` expects the layout it was written in: `lib/` beside
`tests/`, and the `*-accepted.txt` lists and `baseline-<cluster>.txt` files in
`tests/` itself. Two variables move them without editing the script:

| Variable | Default | What it points at |
|---|---|---|
| `VERIFY_LIB_DIR` | `<this directory>/../lib` | `tls-probe.py` and `gpu-claims.py` |
| `VERIFY_DATA_DIR` | this directory | the accepted-exception lists, and where baselines are read and written |

Each list can still be set on its own (`OPERATOR_FIPS_ACCEPTED`,
`NP_DEFAULT_DENY_ACCEPTED`, `MONITORING_ACCEPTED`, `PROMETHEUSRULE_ACCEPTED`,
`IMAGE_FIPS_ACCEPTED`), and an individual setting wins over `VERIFY_DATA_DIR`.

## What each test asserts

A hosted cluster's control plane (API servers, etcd) and its ACS Central
run on the hub. For those checks (T-03's audit path, T-05, T-14), run
with the hub's kubeconfig as well, or they are skipped:

    KUBECONFIG=<hosted> HUB_KUBECONFIG=<hub> ./verify.sh


| ID | Test | Catches |
|---|---|---|
| T-01 | FIPS mode on every node | `fips=1`, `fips_enabled=1`, crypto policy `FIPS`. FIPS cannot be enabled post-install, so a failure means drift or a rebuilt node. |
| T-02 | FIPS *validation* | Reads `fips-cmvp-certificates.md`: WARNs if the running RHCOS differs from the one the record was reviewed against (re-review every upgrade), and compares each node's running OpenSSL FIPS provider version (read via the machine-config-daemon pods) with the certified one. Currently WARNs: the nodes run a post-certification security build. |
| T-03 | Scan freshness + regression | Suites `DONE`, results < 48h, FAIL counts not above `baseline-fail-counts.txt`. **This is the main hardening regression check.** Also checks directly any control whose scanner rule is disabled as a false positive (today: openshift-apiserver `audit-log-path`, OCPBUGS-126610; on a hosted cluster, read from the hub, see below). |
| T-04 | Raw ARF archived | `rawResultStorage.enabled` and bound PVCs — i.e. durable audit evidence actually exists. |
| T-05 | RHACS healthy | Central + SecuredCluster Available, all pods ready, collector on every node. A hosted cluster's Central is the hub's. |
| T-06 | GPU container modality | Node advertises `nvidia.com/gpu`, host driver Running. |
| T-07 | GPU passthrough modality | Node advertises the device resource, `vfio-manager` Running, **host driver absent**, and `permittedHostDevices` present on **both** HCO and the KubeVirt CR. |
| T-10 | Registry allowlist | Compares every image in use (containers and init containers) against `allowedRegistries`, by whole reference, so path-scoped entries (`quay.io/openshift-release-dev`) count. Prevents the `ocp-allowed-registries` foot-gun. An image whose entry in `image-fips-accepted.txt` starts "blocked" (refused by this allowlist, never running) is a WARN with that reason, not a FAIL. |
| T-11 | SCC exceptions known | The 10 privileged SCCs are the expected NVIDIA/KubeVirt set — a *new* one fails the test. |
| T-13 | Storage traffic encrypted | `tlshd` Ready on every eligible node, every NFS StorageClass (one with `nfsvers` or the `pure_file` backend) requests `xprtsec=tls`, and reports the TLS-vs-cleartext mount ratio. **The only check for this** — no scanner inspects CSI mount options. |
| T-14 | etcd backups running | CronJob present and not suspended, newest **successful** job ≤ `BACKUP_MAX_AGE_HOURS` (26) old, backup PV `Retain`. Reads job completion times, not `lastSuccessfulTime`, so manual runs count. No scanner checks for backups at all. A hosted cluster's etcd runs on the hub: the same checks on the hub's `etcd-backup-<cluster>` CronJob. |
| T-15 | Effective TLS | Handshakes against the API server, ingress, OAuth and every kubelet (`../lib/tls-probe.py`). PASS only if TLS 1.3 and TLS 1.2 ECDHE+AES-GCM are accepted and TLS 1.0/1.1, CBC, ChaCha20 and static-RSA are **refused by the server**. A probe that could not be made is a WARN, never a PASS. A target this machine cannot connect to at all is probed again from a hub node when `HUB_KUBECONFIG` is set; that node's FIPS client cannot offer TLS 1.0/1.1, ChaCha20 or static RSA, so the target WARNs naming those four as unproven. Config checks cannot see this; only a handshake shows what FIPS actually leaves on offer. |
| T-16 | File integrity monitoring | The `all-nodes` FileIntegrity is Active, every node's AIDE result is `Succeeded`, and the `file-integrity` alert rule exists. FAIL names the node; an intended change needs a per-node re-init (see `manifests/20-*`). Negative-tested with a canary file in `/etc` on a master. |
| T-17 | No GPU claimed (billing) | GPUs on MOC are billed while claimed. FAILs on any non-terminal pod requesting an `nvidia.com/*` resource (pending included), any Deployment/StatefulSet/DaemonSet/Job/CronJob template requesting one (a template at 0 replicas claims tomorrow), any VM/VMI with a GPU or host device, and any GPU node whose own allocation count is non-zero. `GPU_CLAIM_ALLOW_NS=<regex>` downgrades approved namespaces to WARN; the GPU operator's seconds-long CUDA validator is always a WARN. Logic in `../lib/gpu-claims.py`; negative-tested offline with synthetic objects (no real GPU claimed). |
| T-18 | Operators claim FIPS support | Every installed operator's CSV must carry `features.operators.openshift.io/fips-compliant=true`, or be listed in `operator-fips-accepted.txt`, which makes it a WARN (a recorded gap needing a decision). Any other unflagged operator FAILs, so a new one cannot slip in. The Compliance Operator's scans do not look at installed operators. Record and decisions: `operator-fips-inventory.md`. Negative-tested by dropping an entry from the list. |
| T-19 | Local disks encrypted (3.13.16) | Every LUKS device on every node is LUKS2 with at least one Tang or TPM2 binding (se-core unlocks from its TPM, because it hosts the Tang servers), and no disk or partition holds an unencrypted filesystem (boot and EFI partitions excepted). Skipped on KubeVirt hosted clusters, whose disks are the hypervisor's. |
| T-20 | OAuth token lifetime (3.1.11) | OAuth access tokens expire within 24 hours, and an inactivity timeout is set. A hub also checks every HostedCluster's `spec.configuration.oauth`; a hosted cluster reads its own from the hub. |
| T-21 | Clocks synchronised (3.3.7) | chronyd active and `timedatectl` reports NTP synchronised on every node. |
| T-22 | API audit and forwarding (3.3.1) | The API audit profile is `WriteRequestBodies` or `AllRequestBodies`; the ClusterLogForwarder with the audit input is Ready; Loki dropping lines for size FAILs, rate-limit refusals WARN. The collector pods restarting: a restart in the last hour WARNs, three or more on a pod FAILs (#880). |
| T-23 | USB storage blocked (3.8.7) | `nousb` on the kernel command line or USBGuard active, on every node. |
| T-24 | Hub admission policies | The `compliant-hosted-clusters` and `flashblade-nfs-tls` bindings are on `Deny`. SKIP on a cluster that is not a hub. |
| T-29 | Hosted clusters (hub) | Every HostedCluster Available with an OAuth callback URL, every NodePool with the nodes it asks for. `PARKED_NODEPOOLS=<regex on cluster/pool>` notes pools stopped on purpose instead of failing. SKIP on a cluster that is not a hub. The harness's H-01, H-06, H-07. |
| T-30 | Unrequested GPU protections | The ClusterPolicy's toolkit sets `ACCEPT_NVIDIA_VISIBLE_DEVICES_ENVVAR_WHEN_UNPRIVILEGED=false` (FAIL), and `nvidia-runtimeclass-operator-only` is bound on `Deny` (WARN). oac-apps #208; the harness's C-09. |
| T-31 | Images outside Red Hat's registries | Every running container image not from a Red Hat registry needs a line in `image-fips-accepted.txt`: `ok:` lines PASS, other lines WARN as recorded gaps, an image with no line FAILs. T-18 starts from operators, so a plain chart's image (object-storage-proxy's HAProxy from Docker Hub) never reached it. The harness's T-31. |
| T-32 | Registry exceptions | Each registry in the cluster's `allowedRegistries` outside Red Hat's needs a line in `image-fips-accepted.txt`, matched by prefix, so a bare `quay.io` is not covered by a line for `quay.io/redhat-cop`. A registry no running pod uses WARNs as stale. The harness's T-32. |
| T-33 | Non-RHEL OpenSSL at runtime | The node probe lists every process whose libcrypto is not in a `lib64` directory; pods whose image has a recorded gap WARN, any other FAILs. Go and Java processes do not load libcrypto and are not seen: scan their images with `fips-image-scan.sh` (check-payload). The harness's T-33. |
| T-34 | ACS operator RBAC (RHSB-2026-022) | `rhacs-require-cluster-privileges` (ValidatingAdmissionPolicy and binding) must exist, so only a caller that can list all Secrets and update all Deployments can write SecuredCluster or Central. Missing is FAIL; a binding that only audits or warns is WARN. Skipped where the ACS operator is not installed. |
| T-35 | ACS resources tainted | No `SecuredCluster` or `Central` has `Tainted=True` (the operator found the default edit or admin ClusterRole able to create one, RHSB-2026-022, and deployed nothing). FAIL on any. Skipped where the ACS operator is not installed. Recovery is `HUB-AND-CLUSTER-RUNBOOK.md` 4.11a. |
| T-36 | Node network (runbook 6.3, 13.6) | Every node has exactly one IPv4 default route, via `br-ex`. On a node with a `br-storage` NodeNetworkConfigurationPolicy, the `br-storage` bridge must exist with a physical uplink (not only veths), an IPv4 address, and `ipv4.never-default` and `ipv4.ignore-auto-dns` both `yes`; an empty bridge is up and reaches nothing. A bridge on a node with no such policy (a hub's masters carry empty ones) is noted and not checked. Nameserver counts are not checked: they are 1 to 3 on healthy nodes. Skipped on KubeVirt hosted clusters. Runs off the node probe, so it adds no `oc debug`. |
| T-12 | GPU switch is delegated & constrained | `gpu-modality-switcher` can patch only the GPU nodes (verified by SubjectAccessReview), cannot touch masters or delete nodes, and the admission policy exists. WARNs while the policy is non-enforcing. |

### Unit tests — no cluster needed

`./test-gpu-vm-checks.sh` feeds `lib/gpu-vm-checks.py` synthetic nodes, VMs
and CRs, so each FAIL path runs: two tenants' GPU VMs on one node, a GPU VM
that would block drains, a passthrough resource the webhook would reject, a
GPU VM on a `containerDisk`, a VM label the GPU Operator ignores, a
sandbox mode other than kubevirt, two GPU tenants pinned to one node, and
an unlabelled node in the ClusterPolicy's default passthrough mode. A
properly set up cluster only ever shows the PASS side. Both HyperConverged
layouts are covered (v1 keeps the settings under `spec.virtualization`).

`./test-remediation-ordering.sh` exercises `lib/select-remediations.py`, the
stage 2 selector, against synthetic fixtures. It guards the invariant that
`service-usbguard-enabled` is never applied without
`usbguard-allow-hid-and-hub` in the same batch — enabling usbguard without the
HID/hub allow rule can block console keyboards on baremetal.

It exists because that path **cannot be exercised on the live cluster**: the
operator happened to mark the service rule dependency-blocked, so the
`BLOCKED` branch short-circuits before the ordering check runs. Untested
lockout protection is not protection.

### Not covered here

| What | Where | Why separate |
|---|---|---|
| GPU switch turnaround | `./gpu-switch-timing.sh` | **Mutating** — unloads/reloads the driver |
| Hub infrastructure preflight | `./hub-preflight.sh <hub>` | Checks a hub's infrastructure (BUILD.md I2 to I7), not its compliance, and needs AWS access. Read-only; reads secret metadata, never values. |
| etcd restore rehearsal | `./etcd-restore-rehearsal.sh` | Creates one temporary pod in `etcd-backup`; restores the newest backup into it, serves it, compares with live. Control plane untouched. |
| VM networking / storage / migration | `../vms/test-vm*.sh` | Creates VMs |
| GPU-to-VM end-to-end | `../vms/gpu/test-gpu-vm.sh` | Creates a GPU VM |

## Baseline

`baseline-fail-counts.txt` records jetty's expected compliance FAIL counts
per scan; any other cluster uses `baseline-<cluster>.txt`, named from its API
host (compliant-dev-infra: `baseline-compliant-dev-infra.txt`, 2026-11-19,
5 FAILs from 3 known rules; see its RUNBOOK section 2.9).
T-03 fails if any scan regresses above it.
Hosted workload clusters: `baseline-se-prod-workload0.txt`, `baseline-se-staging-workload0.txt`
and `baseline-compliant-dev-workload0.txt` hold one failing hosted rule
(`cluster-wide-proxy-set`); a count above that means a namespace has no quota
or default-deny, or an operator's pods have no limits. **Re-save it after each remediation
stage**, once you have confirmed the new numbers are the ones you wanted:

```sh
./verify.sh -t t03 --save-baseline
```

Current baseline (2026-10-07, **after stage 2 round two**):

```
ocp4-cis                     8
ocp4-cis-node-master         0
ocp4-cis-node-worker         0
ocp4-moderate               21
ocp4-moderate-node-master    1
ocp4-moderate-node-worker    1
rhcos4-moderate-master       1
rhcos4-moderate-worker       1
```

Progression:

| Scan | initial | after stage 1 | after stage 2 | after round two |
|---|---|---|---|---|
| `ocp4-cis` | 10 | 8 | 8 | 8 |
| `ocp4-moderate` | 25 | 21 | 21 | 21 |
| `ocp4-moderate-node-master` | 4 | 4 | 1 | 1 |
| `rhcos4-moderate-master` | 191 | 191 | 4 | **1** |
| `rhcos4-moderate-worker` | 191 | 191 | 4 | **1** |

Stage 3 (2026-10-08) took platform to 5 / 18 and `ocp4-moderate-node-*` to
0 / 0; the AC-8 notice then took moderate to 16, and NetworkPolicies took
platform to 4 / 15. The platform scans are now named `jetty-ocp4-cis` and
`jetty-ocp4-moderate`, because they run TailoredProfiles. The baseline file
uses the new names.

**Node failures: 377 -> 10 -> 4 -> 2.** The two survivors are one rule on
both pools, `sshd-limit-user-access`, which offers no remediation.

Stage 1 was platform-only (6 rules, 2 CIS + 4 moderate). Stage 2 was node-only
(377 MachineConfigs): **377 node failures → 10**, platform untouched.

## GPU switch turnaround — measured

`./gpu-switch-timing.sh` flips a node between modalities and times how long
until the target mode is actually serviceable (resource advertised **and** the
right pods Ready **and**, for passthrough, the host driver gone).

Measured on `moc-r4pcc02u15`, 2026-10-02, idle cluster:

| Direction | Time |
|---|---|
| `container` → `vm-passthrough` | **73s** |
| `vm-passthrough` → `container` | **208s** |

Re-measured 2026-10-08, after hardening and with default-deny NetworkPolicies
in `nvidia-gpu-operator`: **68s** / **247s**. The return leg's extra time is
in the driver pod's kernel-module build and load, not the network — treat
~3.5–4 minutes as the realistic figure for that direction.

**No reboot in either direction.** The asymmetry is expected: going to
passthrough only unloads the driver and binds `vfio-pci`; coming back has to
load the driver and start the toolkit, device plugin, and validators.

Treat these as a floor. An idle node with images already pulled is the best
case; a node with GPU workloads to evict will be slower.

### Safety

The script refuses to run if any pod requests a GPU or any VMI is running, and
warns if the target node hosts RHACS Central. A label flip evicts nothing, so
it is safe alongside running non-GPU workloads — but **do not** use the
cordon/drain path in `../vms/gpu/test-gpu-switch.sh` on whichever worker is
currently hosting `central` and `central-db`.

> **Check, do not assume.** Those pods move. They were on `moc-r4pcc02u16`
> when this was first written and are on `moc-r4pcc02u15` as of 2026-10-07,
> having relocated during the stage 2 reboots. Run
> `oc get pods -n stackrox -o wide | grep central` before draining anything.

## Known WARNs (expected, not bugs)

Current state: **67 PASS, 0 FAIL, 2 WARN** (2026-10-26).

- **T-02** — the nodes run OpenSSL FIPS provider `3.0.7-cda111b5812c30d4`, a
  security build newer than the certified `3.0.7-395c1a240fbfffd8`
  (`fips-cmvp-certificates.md`). Normal for a current release; it goes in the
  SSP, not the cluster.
- **T-12** — the GPU-switch admission policy is in `Warn`+`Audit`, not `Deny`.
  Deliberate: enforcing a node admission policy before an identity provider
  exists risks locking yourself out. Switch to `Deny` once an IdP is in place.

T-10 no longer warns: `allowedRegistries` is set (`manifests/14-*`), and T-10
now checks every in-use registry against it. Its blind spot is that it only
sees **running** containers — a registry used only by a CronJob, a
scaled-to-zero workload, an operator's `relatedImages` or an ImageStream will
not appear. Inventory those too before editing the allowlist (the manifest
header lists what was checked).

## Gotchas baked into these scripts

Three traps cost real debugging time here. They are commented at the point of
use, and listed together so nobody reintroduces them:

1. **`set -o pipefail` + `grep -q`.** `grep -q` exits on the first match, the
   upstream command gets SIGPIPE (141), and pipefail reports the pipeline as
   failed *despite the match*. This produced a false "no driver daemonset
   Running" in T-06. Both scripts now capture output into a variable and match
   against that instead of piping.
2. **ERE backreferences are not portable.** `grep -E '([0-9]+)/\1'` works in
   BSD/GNU grep and fails in `ugrep`; a grep that errors returns empty, which
   can read as "nothing wrong". Pod readiness is checked with `awk`.
3. **`oc auth can-i --as/--as-group` lies** about impersonated group
   membership — it returned "no" for permissions a `SubjectAccessReview`
   confirmed as allowed. T-12 uses SubjectAccessReview, which is authoritative.
4. **Rescan: annotate the `ComplianceScan`, not the `ComplianceSuite`.**
   `oc annotate compliancesuite <name> compliance.openshift.io/rescan=` is
   accepted and then **silently ignored** — the annotation just sits there
   unconsumed, no scan pods are created, and the suite keeps its old `DONE`
   phase and old results. Annotate each `ComplianceScan` instead; the operator
   consumes (removes) the annotation and re-runs. Verify with:
   ```sh
   oc get compliancescan -n openshift-compliance \
     -o custom-columns='NAME:.metadata.name,PHASE:.status.phase,END:.status.endTimestamp'
   ```
5. **"Fresh" is not the same as "newer than the change you are verifying."**
   T-03's age check passed at 12h (well inside 48h) immediately after stage 2 —
   but the newest scan was the 01:02Z nightly and the nodes had rebooted at
   12:58Z. It reported "matches baseline" for a cluster that no longer existed.
   T-03 now also compares the newest scan against the newest MachineConfig and
   WARNs loudly when the scan is older. **Always rescan after a remediation
   stage; never trust the nightly.**
6. **Scan freshness must come from `ComplianceScan .status.endTimestamp`.** A
   rescan *updates* existing `ComplianceCheckResult` objects rather than
   recreating them, so their `creationTimestamp` is frozen at whenever the rule
   first appeared. T-03 originally measured that and reported freshly-finished
   scans as "2h old"; left alone it drifts upward forever and eventually
   false-WARNs "scans may have stopped" on a healthy nightly schedule. Fixed.
7. **Never wait on `phase` alone after triggering a rescan.** A scan that has
   not started yet still reads `DONE` from the *previous* run, so a poll loop
   checking `phase == DONE` returns instantly and reports stale results as
   fresh. This produced a bogus "nothing changed" comparison after stage 1.
   Gate on `endTimestamp` being newer than the moment you triggered the rescan.
8. **`oc exec ... bash -s <<EOF` needs `-i`.** Without it `oc exec` sends no
   stdin, so `bash -s` runs an empty script and exits 0. The first restore
   rehearsal "completed" having done nothing; only the empty comparison
   afterwards gave it away. Every in-pod block in
   `etcd-restore-rehearsal.sh` now prints a sentinel that the caller checks.
9. **`grep -m1` is the same SIGPIPE trap as #1** (`tar tzf | grep -m1` →
   exit 141 under pipefail). Use a reader that consumes all input
   (`| tail -1`).
