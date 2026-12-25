# Building compliant hubs and clusters, with automation when possible

> **Scope: compliant builds only.** This is for a compliant hub or cluster:
> FIPS, root disks encrypted over Tang, storage over TLS only, node hardening,
> and the compliance stack with its scans and `verify.sh`. It does not describe a
> standard hub or cluster. Steps that differ for one, such as leaving out the
> compliance marker or encryption, are not covered, and following these steps
> will turn the compliance parts on.

How to build a hub, a hosted workload cluster, a VM-backed hosted cluster, or a hub worker, using the
scripts where they exist. Every step says **Automated** (a tool does it) or
**By hand** (a person does it, and the runbook says how). It is the same
build as [HUB-AND-CLUSTER-RUNBOOK.md](HUB-AND-CLUSTER-RUNBOOK.md): that file
has the reasons, the failure modes and the exact values. This one is the
short path through it. Section numbers like 4.3 are the runbook's.

What is built, and what has been run for real, is in
[RUNBOOK-AUTOMATION.md](RUNBOOK-AUTOMATION.md) section 6.

The same builds as a list to work down, with the commands, are in
[BUILD-CHECKLIST.md](BUILD-CHECKLIST.md). Paths here and there start
with `$OAT`, the directory holding your checkouts of oac-apps, oac-infra and
this repo; the checklist's "Set up once" sets it, with `BUILD_HOST` (the FIPS
build host) and `BOOT_URL` (the boot server's URL) and the other variables.

## Assumes

Everything named here is merged (as of 2026-12-18). Not automated, and not
planned to be (RUNBOOK-AUTOMATION.md, "Kept manual"): the OIDC key upload,
the other teams' requests (DNS, FlashBlade realm, Keycloak clients, moc-aws
roles), `Retain` on the etcd-backup volume, and removing kubeadmin.

Tools used (this repo's `tools/` unless noted):
`bmc-node.sh`, `approve-node-csrs.sh`, `retire-workers.sh`,
`aide-reinit.sh`, `check-node-lists.py`; in oac-infra
`hub-images/build.sh`, `hub-images/render-lvms-disk-mc.py` and the `wipe/`
image; in oac-apps `bootstrap/` and `scripts/`.

## A. A hub

| # | Step | How |
|---|---|---|
| A1 | Day-one requests (DNS, AWS roles, Keycloak, FlashBlade realm) and the AWS identity | **By hand**, in parallel. Runbook 2 and 3 |
| A2 | Wipe every node that is being reused, with a record | **Automated.** Turn any hardware RAID off first (runbook 6.2, RAID section), then `bmc-node.sh --bmc <ip> --serial <serial> --url $BOOT_URL/<wipe iso> boot-iso` (the published wipe ISO, currently `wipe-clear2.iso`). The image zero-fills, reads back and prints a `RECORD` line per disk. Keep those lines |
| A3 | Install vars and the three node lists | **By hand** (4.1, 4.2, 13.1). Then check them: `tools/check-node-lists.py <hub> --infra $OAT/oac-infra --apps $OAT/oac-apps` |
| A4 | Build the boot media | **Automated.** On the FIPS build host: `ssh -A <you>@$BUILD_HOST`, `aws sso login`, `./build.sh <hub>`. It also puts USBGuard in the install manifests and renders the worker LVM MachineConfig |
| A5 | Boot the nodes and wait | **By hand:** point `00hosts.yaml` at the ISO and run the boot playbook (4.3). Then `openshift-install agent wait-for install-complete --dir output/<hub>/work` |
| A6 | First checks: FIPS, LUKS and Tang on every disk | **Automated.** `bootstrap/verify-compliance-hub.sh` (replaces the hand commands in 4.3 and 4.4) |
| A7 | Service account issuer and OIDC keys | **Automated, with a decision.** `bootstrap/setup-oidc.sh -f`, which asks before it sets the issuer (4.5). The key upload itself stays manual-by-policy |
| A8 | The hub's values and the compliance marker, one oac-apps PR | **By hand** (4.6, 4.10): copy compliant-dev-infra's, change names and networks. |
| A9 | Bootstrap Argo | **Automated.** `bootstrap/setup-gitops.sh`, then `helm template bootstrap ./bootstrap --set hubName=<hub> \| oc apply -f -` (4.7) |
| A10 | Storage is TLS only, before any volume | **Automated check.** `compliance/tests/hub-preflight.sh <hub>`, every check PASS (4.8) |
| A11 | ACS: init bundle, taint workaround, SecuredCluster | **Automated:** `HUB_KUBECONFIG=$HUB KUBECONFIG=$HUB CLUSTER_NAME=<hub> bootstrap/setup-acs.sh`. Otherwise by hand, 4.11 and 4.11a |
| A12 | Record the etcd backup volume outside the hub | **By hand**, on purpose (4.12): `Retain` on the PV and the FlashBlade volume name into Secrets Manager |
| A13 | Node hardening roll, then AIDE | **By hand** to pause, merge and unpause the pools (4.10). Then **automated:** `tools/aide-reinit.sh` (plan), `--apply` after you have read what changed. One node at a time |
| A14 | Scan, verify, archive the baseline | **Automated checks.** Rescan, then `compliance/tests/verify.sh`. Archive the first results (4.14) |

## B. A hosted workload cluster

Only after the hub passes `verify.sh` (runbook 5).

| # | Step | How |
|---|---|---|
| B1 | Requests: Keycloak client, FlashBlade realm, DNS | **By hand**, in parallel (6.1) |
| B2 | The cluster's values, `hosted-clusters/<hub>/<cluster>/` | **By hand.** Hold the `hosted-clusters` entry back until the workers are ready (6.1) |
| B3 | Boot the workers from the hub's discovery ISO | **Partly automated.** Get the URL: `oc get infraenv -n hardware-inventory hardware-inventory -o jsonpath='{.status.isoDownloadURL}'`. A Lenovo BMC may refuse that URL, so download the ISO, put it on the boot server under a new name and `bmc-node.sh ... boot-iso` it (6.2) |
| B4 | Wipe, with a record | **Automated**, as A2. Replaces the by-hand `wipefs` loop in 6.2 |
| B5 | Approve and label the Agents | **Automated, unproven:** `infra/update-agents.yaml` in oac-infra (matches by BMC address). `--check` matched all four workload0 hosts; never run for real. Otherwise by hand, 6.2 |
| B6 | Merge the `hosted-clusters` entry; get the admin kubeconfig | **By hand** (6.3). Then check the new worker: default route, `br-storage`, nameserver |
| B7 | Compliance values, ACS, audit forwarding | Values and audit forwarding **by hand** (6.5). ACS **automated:** `HUB_KUBECONFIG=$HUB KUBECONFIG=$W0 CLUSTER_NAME=<cluster> bootstrap/setup-acs.sh` |
| B8 | Scan and verify | **Automated checks.** `HUB_KUBECONFIG=$HUB KUBECONFIG=$W0 compliance/tests/verify.sh` (6.6). Expect the two known rules |

If a fix is fighting Argo CD self-heal, `scripts/pause-app-sync.sh <app>` and
`scripts/resume-app-sync.sh <app>` (11.1).

## C. A hub worker: adding, replacing, retiring

The runbook's section 13, in order. Add the new node before retiring the old.

| # | Step | How |
|---|---|---|
| C1 | The three lists name the node | **By hand** (13.1), then `tools/check-node-lists.py`. Merge them **before** the node boots |
| C2 | Wipe with a record | **Automated** (A2). Read the disks back if the `RECORD` lines are lost (13.2) |
| C3 | Render and apply `98-worker-lvms-disk` | **Automated:** `KUBECONFIG=$HUB hub-images/render-lvms-disk-mc.py <hub>` (plan), then `--apply`. **It reboots every worker, one at a time**, so do it when the hub can take that. Without it the new node's LVM disk stays blank |
| C4 | Install by UPI | **By hand** (13.3): fetch the worker ignition from the machine-config server with the `Accept` header, add `/etc/hostname`, `coreos-installer install` to `/dev/disk/by-id/wwn-0x<install disk>` |
| C5 | First boot | **Automated.** `bmc-node.sh ... eject-media`, then `boot-disk-once`, then restart the node (`sudo systemctl reboot` in the live environment; `bmc-node.sh` has no restart action) (13.4) |
| C6 | Approve the CSRs | **Automated.** `KUBECONFIG=$HUB tools/approve-node-csrs.sh --apply --wait <node>`. Run it again for any node whose address changed after a reboot |
| C7 | The five checks | **By hand** (13.6): LUKS and Tang on both disks, `/dev/mapper/lvms` and `vg0`, one default route via `br-ex`, `br-storage` with the port and an address, the FlashBlade from a storage-network pod |
| C8 | Retire the old node | **Automated, in order.** `tools/retire-workers.sh plan <node>`, then `cordon`, `move-etcd`, `drain` with `--apply`, then `bmc-node.sh ... poweroff`, then `delete-node --apply`. Name every outgoing node on every step (13.7) |
| C9 | Remove the node from the lists | **By hand**, one PR each (13.7) |
| C10 | AIDE | **Automated.** `tools/aide-reinit.sh --all --apply` after a node was added or removed |

## D. A VM-backed hosted cluster

A hosted cluster whose workers are KubeVirt VMs on a hypervisor cluster (andalusia
on compliant-dev-workload0). Only after the hub **and the hypervisor** pass
`verify.sh`. No switch, `oac-infra` or wipe steps: the workers are VMs. The long
form is [STEPS-VM-HOSTED-CLUSTER.md](STEPS-VM-HOSTED-CLUSTER.md).

`tools/new-vm-cluster.py` writes the oac-apps files for D2 to D5 and renders
them. It has been run once, on lawnmower, and the files were not merged.

| # | Step | How |
|---|---|---|
| D1 | Requests: Keycloak client, moc-aws roles | **By hand**, in parallel |
| D2 | The hub can reach the hypervisor (`hcp-config` `hypervisorClusters`) | **Automated:** `tools/new-vm-cluster.py` adds the entry. The Secrets Manager secret it names is **by hand** |
| D3 | The hypervisor's side: `hypervisor-cluster.yaml`, the ingress address in its `metallb.yaml` | **Automated:** `tools/new-vm-cluster.py` |
| D4 | The cluster's values: `platform.kubevirt`, pools, networks, addresses, and one pool that stays up | **Automated:** `tools/new-vm-cluster.py`, one CPU pool. A GPU pool is **by hand**, from andalusia's values. No encryption in the guest: the FlashBlade encrypts at rest |
| D5 | Per-cluster component values, and the hub's audit, etcd-backup and guardrails lists | **Automated:** `tools/new-vm-cluster.py`. GPU operator and NFD, if it has GPUs, are **by hand**. No Portworx |
| D6 | Merge; admin kubeconfig; OIDC keys; moc-aws; SSO check | **By hand**, as B6 and the OIDC steps. **Automated:** `setup-oidc.sh -f -n` |
| D7 | GPU pool: scale up in git, check the GPUs | **By hand** to scale; **automated check:** `vms/gpu/test-gpu-hosted-cluster.sh` |
| D8 | The hypervisor's namespace quota; ACS; scan and verify | **By hand** for the namespace; ACS and verify as B7 and B8 |

## What is still by hand, in one list

The requests to other teams. The values files and the three node lists. The
OIDC key upload. `Retain` on the etcd-backup volume. The UPI install commands
on a worker. The five checks on a new worker. Merging and unpausing the
node-hardening roll. Where the wipe record is kept. The ACS registration
secret ([MOC-issues #830](https://github.com/CCI-MOC/MOC-issues/issues/830)),
which only a brand-new cluster can test.

## Before you trust a step

"Automated" means the tool exists, not that it has run for real. The
"Done" and "not proven" tables in RUNBOOK-AUTOMATION.md say which. Today the
steps with no real run behind them are A11 and B7 (`setup-acs.sh`), B5
(`update-agents.yaml`), the `--apply` of C3 (its plan has run) and the USBGuard result of A4, which only a rebuild shows.
