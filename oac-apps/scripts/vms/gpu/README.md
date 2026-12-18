# GPU Passthrough for VMs

Giving a VM a physical NVIDIA GPU, and testing that it works. The scripts
are in `scripts/vms/gpu/`; `scripts/gpu/gpu-switch-timing.sh` times a node's
switch between serving containers and serving VMs.

**Status: passthrough is proven (2026-10-20).** An Ubuntu 24.04 VM was
given one H100; the guest saw it on its PCI bus (tier 1), the 580-server
driver bound it and `nvidia-smi` reported *NVIDIA H100 80GB HBM3* (tier 2),
and a CUDA kernel returned correct results with 15.4 GB/s host-to-device
(tier 3). Four 1-GPU VMs ran at once on one node, each on a different GPU,
and all passed. Two fixes were needed on the way:

- **`vfio_iommu_type1` was not loaded on the node.** The GPU Operator's
  VFIO manager loads `vfio-pci` but not this backend, and every GPU VM
  failed with `failed to setup container for group 42: No available IOMMU
  models`. `setup-passthrough.sh` checks for it.
- **The in-guest driver install hung** until its 25-minute timeout. The
  script exported `DEBIAN_FRONTEND`, which `sudo` drops, so a package could
  stop to ask a question with no terminal (likely, not proven). The script
  now passes the settings after `sudo` and closes stdin.

## Cost warning

**Claimed GPUs are billable on MOC, idle or not, pod or VM.** Delete any
workload you create here when you are finished.

| Script | Claims a GPU |
|---|---|
| `test-gpu-vm.sh` | yes: a VM with a GPU hostDevice |
| `test-gpu-tenant-pinning.sh` | yes: every passthrough GPU on `NODE_A`, briefly one on `NODE_B` |
| `setup-passthrough.sh`, `test-gpu-hosted-cluster.sh` | no |
| `scripts/gpu/gpu-switch-timing.sh` | no, and it refuses to run if anything else holds one |
| `compliance/tests/verify.sh` (T-06, T-07) | no: reads node state only |

The GPU Operator's own daemonsets (driver, device plugin, `vfio-manager`,
DCGM) bind and advertise the hardware but never request it as a pod
resource, so they are not billable.

## The thing to understand first

A GPU node's cards serve **either** containers **or** VMs, not both and not
some of each. With `sandboxWorkloads` enabled, the NVIDIA GPU Operator reads
a per-node label, `nvidia.com/gpu.workload.config`, and deploys one of two
mutually exclusive stacks on that node:

| Label value | What the operator runs | What the node advertises |
|---|---|---|
| `container` | driver, container-toolkit, device-plugin, DCGM, GFD | `nvidia.com/gpu` |
| `vm-passthrough` | `vfio-manager` (binds the cards to `vfio-pci`), sandbox-device-plugin | a device-specific name, e.g. `nvidia.com/GH100_H100_SXM5_80GB` |
| `vm-vgpu` | vGPU host driver and vgpu-device-manager | out of scope here: needs an NVIDIA AI Enterprise entitlement and a license server |

The unit is the **node**: there is no supported way to leave two of a
node's four GPUs serving containers while the other two back VMs. Switching
is a label change and needs no reboot after one-time setup, but every
GPU-holding pod must be off the node first, because the NVIDIA kernel driver
will not release a card another process has open.

**GPU VMs and RDMA do not share a node.** GPU passthrough needs the IOMMU on
(`vfio-pci` cannot claim a card without it). On an earlier cluster, RDMA
tests (NCCL, plain `ib_write_bw`) failed badly until the IOMMU was off. So
an RDMA node needs `amd_iommu=off` (a dedicated MachineConfigPool and a
reboot), and moving a node between the RDMA role and the GPU-VM role costs a
reboot. Plan GPU nodes as two pools. No Compliance Operator profile checks
the IOMMU.

## Scripts

| File | Who runs it | What it does |
|---|---|---|
| `setup-passthrough.sh` | admin | Reports, and with `APPLY=1` configures, one node for passthrough; teaches KubeVirt the device |
| `test-gpu-vm.sh` | project user | Boots a VM with a GPU and verifies it in three tiers |
| `test-gpu-tenant-pinning.sh` | admin, then project users | Whether a project node selector keeps each tenant on its own GPU node |
| `test-gpu-hosted-cluster.sh` | hub admin, hypervisor admin | Whether a KubeVirt hosted cluster's GPU NodePool is set up as GPU VMs need (oac-apps #212): the pool has its nodes, each VM holds its GPUs with dedicated CPUs, and the guests see them. Read-only |
| `scripts/gpu/gpu-switch-timing.sh` | admin | Times a node's switch between `container` and `vm-passthrough` and back |

## Prerequisites

Beyond `oc`, `virtctl`, `python3` and OpenShift Virtualization:

1. **OpenShift Virtualization running on the GPU nodes.** A GPU node without
   `kubevirt.io/schedulable=true` cannot host a VM at all.

   ```bash
   oc get nodes -l nvidia.com/gpu.present=true \
     -o custom-columns='NODE:.metadata.name,KUBEVIRT:.metadata.labels.kubevirt\.io/schedulable,GPUS:.status.allocatable.nvidia\.com/gpu'
   ```

2. **IOMMU enabled on the node.** Ground truth is whether the kernel
   populated IOMMU groups:

   ```bash
   oc debug node/<node> -- chroot /host ls /sys/kernel/iommu_groups | wc -l   # want > 0
   ```

   On AMD nodes the IOMMU is on by default from the firmware table, with no
   kernel argument; the H100 nodes here report over 100 groups. If kernel
   arguments are needed, how to apply them depends on the topology: a
   standalone cluster uses a MachineConfig (the node reboots), while a
   hosted cluster has no MachineConfig API and the arguments live on the
   NodePool in the management cluster (a platform-team request).
   `setup-passthrough.sh` detects which case it is and says so.

   ```bash
   oc get infrastructure cluster -o jsonpath='{.status.controlPlaneTopology}'   # External => hosted
   ```

3. **The GPU Operator with `sandboxWorkloads.enabled`.** If it is off,
   `setup-passthrough.sh` turns it on, pinning `defaultWorkload: container`
   so unlabelled nodes behave as before.

## Setting a node up

Read-only first. It reports current state and what it would change:

```bash
cd scripts/vms/gpu
NODE=<gpu-node> ./setup-passthrough.sh
```

Then, after the node's GPU workloads are drained:

```bash
NODE=<gpu-node> APPLY=1 ./setup-passthrough.sh
```

That enables `sandboxWorkloads`, labels the node `vm-passthrough`, waits for
the sandbox device plugin to advertise the card, discovers the resource name
rather than guessing it, and adds the PCI id to
`HyperConverged.spec.permittedHostDevices` with
`externalResourceProvider: true`, which tells KubeVirt the NVIDIA plugin owns
advertising that device. Going back:

```bash
NODE=<gpu-node> APPLY=1 TARGET_WORKLOAD=container ./setup-passthrough.sh
```

| Variable | Default | Notes |
|---|---|---|
| `NODE` | none | required; the script will not pick a node for you |
| `APPLY` | `0` | `1` mutates; otherwise report only |
| `TARGET_WORKLOAD` | `vm-passthrough` | or `container` |
| `PCI_ID` | discovered | e.g. `10DE:2330`; set it if `oc debug` is blocked |
| `GPU_OPERATOR_NS` | `nvidia-gpu-operator` | |
| `AS_ADMIN` | `--as=system:admin` | set empty if you are cluster-admin without impersonate rights |

**Turn on the static CPU manager whenever a node goes to `vm-passthrough`.**
GPU VMs should get dedicated CPUs (KubeVirt `dedicatedCpuPlacement`): with
shared ones, time to first token was 9-11% higher than on bare metal; with
dedicated ones it matched (2026-10-29). A VM asking for dedicated CPUs never
schedules on a node without the kubelet's static CPU manager.
`setup-passthrough.sh` checks for it and says what to set if it is missing.
The setting can stay when the node goes back to `container`.

## GPU VM test

```bash
cd scripts/vms/gpu
./test-gpu-vm.sh
```

Provisions a root disk through CDI, boots a VM with the GPU attached, and
verifies it in three tiers. The tiers exist because the three claims fail
independently: when one fails the ones above it are reported as skipped, not
failed, so the output says how far the platform got.

| Tier | Check | What it proves |
|---|---|---|
| 0 | DataVolume `Succeeded`, VM reaches `Ready` | Setup. A GPU VM that cannot be scheduled is diagnosed early from the virt-launcher pod's events |
| 0 | `deviceStatus.gpuStatuses` names the device | KubeVirt's own record of what it handed over |
| 1 | Guest's PCI bus has an NVIDIA 3D controller | The passthrough plumbing works: IOMMU, `vfio-pci`, `permittedHostDevices`, q35 |
| 2 | `nvidia-smi` in the guest reports the card | The device is functional, not merely visible |
| 3 | A CUDA kernel runs on each GPU and returns correct results | The GPU does real work; also a host-to-device bandwidth figure across the passthrough path |

It also reports, without failing, the VMI's `LiveMigratable` condition and
`nvidia-smi nvlink -s` and `topo -m` from inside the guest.

The guest defaults to Ubuntu 24.04 (`quay.io/containerdisks/ubuntu:24.04`),
which ships NVIDIA's datacenter drivers in its own archive, so tier 2 is one
`apt-get install`. The driver install is deliberately not in cloud-init:
inline `userData` is capped at 2048 bytes and these namespaces cannot create
Secrets, so it goes over `virtctl ssh` after boot.

| Variable | Default | Notes |
|---|---|---|
| `NAMESPACE` | `mm-test` | also honours `PROJECT` |
| `GPU_RESOURCE` | discovered | the sandbox plugin's resource name, found from node allocatables |
| `GPU_COUNT` | `1` | |
| `NODE` | any | pin the VM to a node |
| `IMAGE_URL` | `docker://quay.io/containerdisks/ubuntu:24.04` | |
| `BOOT_MODE` | auto | `dv` imports the image into a PVC; `containerdisk` boots it ephemerally. **`containerdisk` does not work with a GPU** (below) |
| `GUEST_USER` | `ubuntu` | |
| `DRIVER_BRANCH` | `580` | tried first; falls back to `ubuntu-drivers install --gpgpu` |
| `DRIVER_INSTALL` | unset | override the whole tier-2 install command for a non-Ubuntu guest |
| `MAX_TIER` | `3` | `2` skips the CUDA toolkit download |
| `MEMORY` | `16Gi` | every byte is pinned in host RAM |
| `DISK_SIZE` | `40Gi` | distro, driver and toolkit |
| `KEEP_VM` | `0` | `1` leaves the VM up for `virtctl console` |

**Things that bite**

- **Guest memory is locked, not requested.** VFIO DMA needs every guest page
  present and pinned, so a 16Gi GPU VM reserves 16Gi of host RAM outright,
  plus launcher overhead for the card's BARs. If VMs fail to start with memory
  errors, `HyperConverged.spec.additionalGuestMemoryOverheadRatio` is the knob.
- **A GPU VM cannot live migrate.** A host device's state has nowhere to go,
  so KubeVirt reports `LiveMigratable=False` and the VM is pinned to its node.
  The VMs here set `evictionStrategy: None` instead of `LiveMigrate`, which
  would leave a node drain blocked on a migration that can never be
  scheduled. Drains, upgrades and MachineConfig rollouts hard-kill a GPU VM;
  that is a platform property, and it needs saying before GPU VMs are offered
  to researchers.
- **`containerDisk` does not work with PCI passthrough on CNV 4.22.9.**
  Isolated to one variable: a `containerDisk` VM with no GPU boots and reports
  `Ready=True`; the identical VM with one passthrough GPU added hangs.
  Memory, SELinux and QoS were ruled out; the root cause is not known. A GPU
  VM needs a real PVC, so a real StorageClass.

## Tenant pinning

`test-gpu-tenant-pinning.sh` checks the mechanism that keeps each tenant on
its own GPU node: the platform admin annotates each tenant's project with
`openshift.io/node-selector`, OpenShift merges it into every pod the
project creates (VM launcher pods included) and rejects pods that ask for a
different node. It needs two vm-passthrough nodes (`NODE_A`, `NODE_B`) and
checks that a tenant cannot change its own selector, that its VMs and pods
stay on its node, and that a VM or pod asking for the other node is rejected
or never runs there. It also reports, without judging, that an unpinned
project can still land next to a pinned tenant: a cluster-wide default node
selector or a project template has to close that gap.

## Switch timing

`scripts/gpu/gpu-switch-timing.sh -n <node>` flips a node between modalities
and times how long until the target mode is serviceable. Measured on an idle
cluster: 73s to `vm-passthrough` and 208s back (68s and 247s after
hardening, with default-deny NetworkPolicies in the GPU operator
namespace), with no reboot either way. The return leg is slower because the
driver pod has to build and load its kernel module. Treat these as a floor:
a node with GPU workloads to evict will be slower. It refuses to run if
anything holds a GPU.
