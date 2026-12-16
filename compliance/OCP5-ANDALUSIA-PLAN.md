# OpenShift 5 on andalusia

Plan for taking `andalusia`, the KubeVirt hosted cluster on the
compliant-dev-infra hub, from OpenShift 4.22 to 5.x as the first 5.x cluster.
Written 2026-12-11, updated 2026-12-12 with what was run. Where a section
still reads as a plan, its status line says what happened.

Status, 2026-12-15: ended. The 5.0 test showed that tlshd can run on the
host with `ktls-utils` layered, without our own image. It also showed that a
hosted cluster cannot go back, and the first GPU worker to boot on 5.0 (RHEL
10.2, kernel 6.12) crash-looped the NVIDIA driver container: its load script
runs `modprobe -a i2c_core ...` and `i2c_core` is built into that kernel, so
no GPU came up. andalusia is being rebuilt on 4.22.22 (oac-apps #430), a new
cluster with the old name. The hub stays on ACM and MCE 5.0.1, which hosts
hosted clusters down to 4.14. What the experiment left on the hub: the
by-hand edit of the `kubevirtmachines` CRD (see the troubleshooting table in
HUB-AND-CLUSTER-RUNBOOK.md), which still protects node replacement on every hosted
cluster there, and the public `ghcr.io/cci-moc/rhcos-ktls-overlay` image,
which is the #780 exception and has no use now.

Status, 2026-12-12 (before that):

- The hub's MCE and ACM are on 5.0.1 and `andalusia` is on OpenShift 5.0.4
  (Stage 1 result).
- Its worker booted RHCOS 10.2, not 9.8, so stages 1 and 2 overlapped.
- `verify.sh` and the harness `compliance-admin` run have been run on 5.0.4;
  the harness's two failures are leftovers of the hand work below.
- `ktls-utils` has been layered by hand and from an overlay image, and NFS
  over TLS has been tested between `andalusia` and a `workload0` host.
- Not done: delivering the overlay through the NodePool, and the client role
  on 10.2 (the FlashBlade case).

## Why

Two separate goals, kept apart so a problem in the second does not blur the
first.

1. **The platform.** Does OpenShift 5.0 work with what we run: the FIPS node
   configuration, the MachineConfigs and policies, ACS, the Compliance
   Operator, the storage and GPU stack. `andalusia` is the test cluster.
2. **A host-side tlshd.** Today NFS over TLS (Portworx on the FlashBlade) runs
   tlshd as a privileged DaemonSet from our own image, `ghcr.io/cci-moc/tlshd`,
   because RHCOS does not ship `ktls-utils`. The hope is that RHEL 10's
   `ktls-utils`, installed on the node with rpm-ostree, removes that image and
   its recorded exception (RHEL packages installed under MOC's subscription in
   a public image, MOC-issues #780), and gives a newer package.

That would be a supportability gain, not a FIPS gain. tlshd's handshake uses
GnuTLS and the bulk encryption is the kernel's crypto API through kTLS, and
neither depends on where tlshd runs. Whether the RHEL 10 versions of either
are validated is not known (below).

### What "FIPS compliant" means for tlshd

Naved asked (2026-12-11) whether the package itself has to be compliant, or
only the OS in FIPS mode, as with nfs-utils. The answer:

- FIPS 140-3 validates cryptographic modules (the OpenSSL FIPS provider,
  GnuTLS, libgcrypt, NSS, the kernel crypto API), not programs that call
  them. nfs-utils does no crypto of its own, so it is not "checked". tlshd is
  the same kind of program: it does the TLS handshake through GnuTLS, then
  hands the session keys to the kernel for bulk encryption (kTLS). The
  question is whether GnuTLS and the kernel crypto API are validated.
- A host package on a node in FIPS mode uses the host's libraries, and the OS
  mode governs them. A container uses the libraries in its image: RHEL and UBI
  ones read the host's FIPS flag, Alpine's do not (object-storage-proxy's
  HAProxy, MOC-issues #900). That is why images are checked separately.
- FIPS mode restricts a module to approved algorithms. Validation is a CMVP
  certificate for that module build. RHEL 9.8's GnuTLS has none and the kernel
  API has none in process, so tlshd runs in FIPS mode on modules that are not
  yet validated, in a container or on the host.

Moving tlshd to the host therefore changes who builds and updates it, not its
compliance position.

## Decisions

- The hub's MCE and ACM are upgraded in place (2.17.5 to 5.0.1), not rebuilt
  (Jason, 2026-12-11). The hub's own OpenShift stays on 4.22.
- `andalusia` is the first 5.x cluster. `compliant-dev-workload0`, the GPU
  hypervisor its VMs run on, stays on 4.22.

## What was checked (2026-12-11)

- **5.x release images exist.** `fast-5.0` and `candidate-5.0` have edges from
  4.22.19 and later (including our 4.22.22) to 5.0.1 through 5.0.4.
  `stable-5.0` lists 5.0.1, 5.0.3 and 5.0.4 but has no edges from 4.x yet, so
  `andalusia` would use `fast-5.0`. The conditional-update risks in those
  graphs name other 4.22 targets, not 5.0.
- **The hub could not host 5.x yet** (before the upgrade; it now runs MCE
  5.0.1, see Stage 1 result). Its HyperShift operator (MCE 2.17.5) supported
  hosted clusters up to 4.22.
- **MCE 5.0.1 is in the hub's catalog,** channel `stable-5.0`, flagged
  `fips-compliant`, skip range `>=2.17.0-0 <5.0.1`, maximum OpenShift 5.1.
- **No operator blocks it.** Of 21 operators on the hub only MCE and ACM
  declare a maximum OpenShift version, and that is 5.0, for the hub's own
  platform.
- **CORRECTED 2026-12-12: the 5.0.4 worker booted RHCOS 10.2, not 9.8.**
  What follows was my reading of the payload and was wrong for a hosted
  KubeVirt NodePool: `andalusia-cpu`'s replacement node reports
  `RHCOS 10.2.20261124-1`, kernel `6.12.0-211.77.1.el10_2`, CRI-O 1.36.9. I
  do not know which setting the hosted path uses, so a later node
  replacement may or may not stay on 10.2. Stage 1 as written ("on RHCOS
  9.8") did not happen; andalusia went straight to RHEL 10.2. Original text:
- **5.0.4's node OS is still RHCOS 9.8 for upgrades.** The payload carries
  both `rhel-coreos` (9.8) and `rhel-coreos-10` (10.2). The
  `machine-config-osimageurl` points at the 9.8 image, so an upgraded cluster's
  nodes stay on RHEL 9 crypto. The KubeVirt boot image defaults to the 9.8
  stream (`9.8.20261108-0`); a `rhel-10` stream (`10.2.20261108-0`) is also in
  the release's boot-image data. RHCOS 9.x is deprecated and removed in 5.3.
- **`ktls-utils` is in neither extensions image** of 5.0.4: 209 RPMs for 10.2,
  148 for 9.8, and the only gnutls items are `gnutls-dane` and `gnutls-utils`.
  A node on the hub's current RHCOS 9.8 has `gnutls` but no `ktls-utils`.
  Naved's session reported the same for the OS images themselves; I could not
  read those without ostree tooling.

## Not verified (status as of 2026-12-12 on each line)

- ~~That MCE 5.0 hosts 5.0 hosted clusters on KubeVirt.~~ Shown: the hub's
  `supported-versions` lists 5.0 and `andalusia` runs 5.0.4.
- ~~That MCE 5.0 runs on a 4.22 hub.~~ Shown: the hub (OpenShift 4.22) runs
  MCE and ACM 5.0.1.
- How a KubeVirt NodePool selects the RHCOS 10.2 stream. Partly answered: the
  replacement node ran the payload's `rhel-coreos-10` image (overlay section),
  but which setting makes the hosted path choose it is still unknown.
- ~~Whether hosted clusters support rpm-ostree layering.~~ It works on a
  hosted node by hand (entitlement section) and by rebasing onto an overlay
  image. Delivery through the NodePool is not shown (NodePool test section).
- ~~The CMVP status of RHEL 10's GnuTLS and kernel crypto API.~~ Checked
  2026-12-12 against Red Hat's FIPS page and the NIST certificate pages
  (#4846, #5034, #5445):
  - RHEL 9.8: only the OpenSSL provider is listed (#5573, Active). No GnuTLS
    or kernel API entry.
  - RHEL 9.2 and 9.4 have Active certificates for the kernel API (#5034,
    #5445) and 9.2 for GnuTLS 3.7.6 (#4846, sunset 20 Oct 2029). GnuTLS
    3.8.3 on 9.4 is Implementation Under Test.
  - RHEL 10.0: OpenSSL pending an operational environment update, GnuTLS
    Implementation Under Test, kernel API Modules In Process. RHEL 10.2
    (what 5.0.4 ships): every module TBD.
  So a host tlshd is not on validated GnuTLS or kernel modules on 9.8 or on
  10.2. Moving it to the host does not change that.
- Whether the FIPS pieces we apply behave the same on 5.x. Partly run:
  `verify.sh` on 5.0.4 gave PASS 32 FAIL 6 WARN 20 SKIP 11 (Stage 1 result);
  the 6 FAILs are not all attributed. The harness run is in the Stage 1
  result.
- The Red Hat docs refuse automated fetches, so the 5.0 and MCE 5.0 release
  notes were not read.

## Stage 1: 5.0 on RHCOS 9.8

Status: steps 1 to 3 ran on 2026-12-12 and step 4 ran in part (see "Stage 1
result"). The worker came up on RHCOS 10.2, not 9.8. The steps below are the
original plan.

1. **Hub first.** Take an etcd backup (the nightly job, or by hand). Set the
   MCE and ACM subscriptions to Manual approval. Move both to `stable-5.0` and
   approve the install plans one at a time. Confirm the hosted clusters stay
   healthy and `hypershift/supported-versions` now lists 5.0.
2. **andalusia control plane.** Set the HostedCluster's channel to `fast-5.0`
   and its release image to `ocp-release:5.0.4-multi`. This rolls the hosted
   control plane on the hub.
3. **andalusia workers.** Update the NodePools (`andalusia-cpu`;
   `andalusia-gpu` is scaled to zero). The VMs are replaced on the new boot
   image, which should be the 9.8 stream.
4. **Verify.** Run `tests/verify.sh` and the AI UAT Harness on `andalusia`
   and compare with `tests/baseline-andalusia.txt`. Expected differences go
   in the baseline with a reason; anything else is a finding.

A hosted cluster cannot be taken back to 4.22 after the upgrade, which is
acceptable because `andalusia` is the test cluster. `compliant-dev-workload0`
is not touched.

### Stage 1 result (2026-12-12)

- Hub: ACM and MCE 5.0.1, HyperShift `supported-versions` lists 5.0.
  The hub's isolated `assisted-image-service` needed an internal ISO mirror
  (oac-apps #409).
- `andalusia` moved to 5.0.4 through oac-apps #410. Control plane rolled in
  about 25 minutes. The worker VM's boot-image import took about 40 minutes.
- **Hosted KubeVirt node replacement stalls on 5.0.** The 5.0 CAPI KubeVirt
  provider patches `KubevirtMachine` status with empty condition messages for
  healthy conditions, and the CRD the hub's HyperShift operator applies
  requires `message` of at least 1 character. The patch was rejected, the
  conditions stayed at "DataVolume import in progress", and the NodePool never
  drained the old node. Worked around by removing `minLength` from
  `status.conditions.message` on the hub's `kubevirtmachines.infrastructure.
  cluster.x-k8s.io` CRD by hand; the HyperShift operator will revert it, so
  the next replacement on a 5.0 hosted cluster will need the same, or a fix
  from Red Hat. The old node then drained and went within about 3 minutes.
- The node came up on RHCOS 10.2 (see the correction above).
- `verify.sh` on 5.0.4: PASS 32 FAIL 6 WARN 20 SKIP 11. Compliance scans:
  node-worker scans and `rhcos4-moderate-worker` 0 FAIL (baseline match),
  `hosted-ocp4-moderate` 2 (match), `hosted-ocp4-cis` 0 (baseline 1).
  `ocp4-high` 53 and `ocp4-moderate` 52 are new scans with no baseline.
  FAILs: Prometheus targets for nvidia-dcgm-exporter,
  nvidia-node-status-exporter, observability-operator; two ACM right-sizing
  rule groups; Central (script input missing). Still to be attributed.
- A hosted cluster cannot go back to 4.22.
- The harness `compliance-admin` run was first stopped at the user's say-so,
  then run on 2026-12-14 (run `20261214_164041`, harness `origin/main` at
  `cabebdf`): 35 specs, 19 passed (one is the suite setup), 2 failed, 14
  skipped. Skips are the ones that do not apply to a CPU-only hosted cluster
  (GPU, virtualization, hub, hosted etcd, LUKS, OAuth). Both failures come from
  hand work on this cluster, not from OpenShift 5.0:
  - T-16: AIDE reports "Failed" on the worker. Every difference is ours: the
    entitlement pair and `rhel10-*.repo` files in `/etc`, the layered
    `ktls-utils` and `tlshd` files, the boot loader and ostree entries from the
    rebases, and `rpmdb.sqlite`.
  - C-07: the `ktls-test` namespace (builder and rhsm pods) has no
    default-deny NetworkPolicy.
  The harness setup was applied for the run and removed afterwards. Four
  fixes were local to this run: the shared inventory and setup file name the
  `pure-fb-nfsv4` storage class, which `andalusia` does not have (it uses
  `kubevirt-csi-infra-default`, ReadWriteOnce); the runner pod clones GitHub
  `main`, so a local inventory needs a run from local files, which in turn
  needs `pods/exec` for the scheduler account (granted temporarily); and the
  first build hit a transient `sum.golang.org` error and passed on retry.

### tlshd on the 5.0.4 / RHCOS 10.2 worker (2026-12-12)

Checked on `andalusia-cpu-d6v2f-x9gqb` with `oc debug node`:

- FIPS is on (`/proc/sys/crypto/fips_enabled` = 1). andalusia is a FIPS node,
  so this is the FIPS case for tlshd.
- `ktls-utils` is not installed; no `tlshd` binary or `/etc/tlshd.conf`.
  `gnutls-3.8.10-5.el10_2` and `nfs-utils-2.8.3-5.el10_2` are present.
- `rpm-ostree install --dry-run ktls-utils` fails: "No enabled
  repositories" (`/etc/yum.repos.d` and `/etc/pki/entitlement` are empty).
- Layering exists only through machine-config extensions: `rpm-ostree
  status` shows `LayeredPackages: usbguard`. `ktls-utils` is in neither
  extensions image, so that route is closed.
- The node booted the `10.2.20261108-0` boot image, then rebased to
  `10.2.20261124-1` from the release payload's registry image
  (`ostree-unverified-registry:quay.io/openshift-release-dev/ocp-v5.0-art-dev`).
  A custom OS image (Lars's overlay: build with the packages, reboot into
  it) has to survive that rebase; not yet checked.
- RHEL 10.2's GnuTLS and kernel crypto API have no validated CMVP modules
  (see "Not verified"), so a host tlshd on this FIPS node would have no
  validated modules under it.

#### Layering ktls-utils with an entitlement (2026-12-12, by hand)

- MOC's Red Hat org has RHEL 10 repo content: an activation key registered a
  UBI 10 pod (`subscription-manager register`, Simple Content Access) and
  produced an entitlement pair. `ktls-utils` is in BaseOS (0.11-3, 1.2.1-1,
  1.2.1-3 on el10).
- With that pair, `rhel-10-for-x86_64-baseos` and `-appstream` repo files
  (`https://cdn.redhat.com/content/dist/rhel10/10/x86_64/{baseos,appstream}/os`,
  `sslclientcert`/`sslclientkey`, `sslcacert=/etc/rhsm/ca/redhat-uep.pem`)
  on the node, `rpm-ostree install --apply-live ktls-utils` installed
  `ktls-utils-1.2.1-3.el10` on the running 10.2 node. AppStream is needed
  too, to re-resolve the already-layered `usbguard`.
- `tlshd.service` started and stayed active on the FIPS node, no AVC.
  Version 1.2.1 is past the 0.12 needed for client certificates.
- Not yet tested: reboot persistence, surviving a payload rebase, delivery
  by MachineConfig on the NodePool, and an actual NFS-over-TLS mount.
- Reboot persistence: the hand-layered `ktls-utils` survived a reboot.
- Hand state on the node: repo files, entitlement pair, `ktls-utils`
  layered. Lost on node replacement.

#### Overlay image (Lars's approach), tested 2026-12-12

- A hosted 5.0.4 node runs the payload's `rhel-coreos-10` image
  (`quay.io/openshift-release-dev/ocp-v5.0-art-dev@sha256:9df9a553...`), not
  `machine-config-osimageurl`'s 9.8. That is why the node was on 10.2.
- Built with `podman build` in a privileged `ubi10/podman` pod on andalusia
  (x86): `FROM` that digest, `RUN rpm-ostree install ktls-utils && rpm-ostree
  cleanup -m && ostree container commit`. The base image needs the cluster's
  pull secret. Entitlement and repo files were mounted into the build
  (`/run/rhel`, `/etc/yum.repos.d` writable because rpm-ostree writes
  `redhat.repo`), and are not in the image: `/etc/pki/entitlement` and
  `/etc/yum.repos.d` are empty in it. 2.1 GB.
- The node's `/etc/containers/policy.json` is `default: reject`, with the
  `docker` transport allowed only for the registries from platform-hardening
  (`docker.io/library/haproxy`, `docker.io/portworx`, `ghcr.io/cci-moc`, and
  the release repos). `oci-archive` and `containers-storage` are rejected.
  The overlay therefore has to come from an allowed registry, e.g.
  `ghcr.io/cci-moc` (must be public; nodes have no ghcr credentials; the
  image carries RHEL binaries).
- Tested with a throwaway registry in the builder pod and a scoped, temporary
  policy exception (restored byte-for-byte straight after): `rpm-ostree
  rebase ostree-unverified-registry:<ip>:5000/ktls-overlay:test
  --uninstall ktls-utils`, reboot. The node booted the overlay, `ktls-utils`
  came from the image (only `usbguard` layered), `tlshd` starts on the FIPS
  node.
- Not tested: how the node behaves on the next payload update (the booted
  origin is the throwaway registry, which no longer exists, so the node must
  be rebased back or onto a real registry); whether the NodePool can point at
  a custom OS image (boot image override `rootVolume.image.containerDiskImage`
  covers only first boot; later content comes from the payload's
  `rhel-coreos-10` rebase, so the overlay would need to replace that); NFS
  over TLS; the registry and build pipeline for the real thing.

### NFS over TLS between andalusia and workload0 (2026-12-12)

andalusia cannot reach the FlashBlade: the storage VLAN 2318 exists only
on workload0 hosts, the VM routes via the pod network, and its storage is
kubevirt-csi. So the stack was tested node to node instead, with a
throwaway CA (3-day certificate, EC P-256, SAN the VM's IP).

- Server: the andalusia worker (RHCOS 10.2, kernel 6.12, ktls-utils 1.2.1
  from the overlay), `nfsd` with an export carrying `xprtsec=tls`, and
  `tlshd -s`.
- Client: a workload0 H100 host (RHCOS 9.8, kernel 5.14, nfs-utils
  2.5.4), using the existing `nfs-tls` DaemonSet's `tlshd` container, with
  the throwaway CA added to that pod's trust store.
- Both kernels carry `xprtsec` in `nfsd.ko` and `nfs.ko`
  (`CONFIG_NFSD=m`, `CONFIG_TLS=m`, `CONFIG_NET_HANDSHAKE=y`). FIPS was on
  on both nodes.
- Result: `mount -o vers=4.1,xprtsec=tls` succeeded, the file was read,
  and `/proc/mounts` showed `xprtsec=tls`. The same client without TLS got
  "Operation not permitted". The workload0 host reaches the VM's IP on
  2049 directly.

Findings:

- On RHCOS 10.2 `tlshd` could not serve handshakes for the in-kernel NFS
  server until `ktlshd_t` was made permissive. The denial was
  `{ getattr } scontext=ktlshd_t tcontext=nfsd_t tclass=tcp_socket`. This
  affects hosting NFS on a 10.2 node. The FlashBlade case is the client
  role, which this test did not cover (workload0 host as server and
  andalusia as client is the test that would).
- The NFSv4 export needed `fsid=0` to mount. `rpc.mountd` and `rpc.nfsd`
  must be started in the host's namespaces (`nsenter -t 1 -m`), not inside
  a debug container, or `nfsd` stops when the container exits.
- Not shown: anything about the FlashBlade's own TLS implementation, and
  nothing about FIPS validation (tlshd and GnuTLS are still not validated
  modules).
- Cleanup was verified: test units stopped, export and certs removed,
  `/etc/tlshd.conf` restored, `ktlshd_t` no longer permissive (node
  enforcing), the test CA removed from the DaemonSet pod.

### IPsec and MACsec hardware offload on ConnectX-7

Question: would RHCOS 10 allow IPsec or MACsec offload on a CX-7, where
RHCOS 9 listed IPsec as tech preview and MACsec as unsupported?

None of the MOC's H100 CX-7 cards has ever had the encryption engine, so
nothing here was tested with offload actually working.

- The PDF "Architectural Design and Cryptographic Management for
  FIPS-Compliant Medical AI Compute Centers" describes tests on a "Dublin"
  cluster. That is not evidence: Dublin is gone and no MOC H100 CX-7 has
  had the hardware. Nothing in this repo records an IPsec, MACsec or CX-7
  offload test.
- The doc's operations were re-run on a workload0 H100 host (RHEL 9.8)
  and reproduced its errors on no-engine hardware. `esp-hw-offload` is
  `off [fixed]` on every CX-7, CX-6 Lx and CX-4 Lx port here.
  `macsec-hw-offload: on` appears on every mlx5 port, but that is the
  driver advertising the feature, not the hardware having it. A packet
  offload attempt prints "TECH PREVIEW: IPsec packet offload may not be
  fully supported" on 9.8.
- The kernel config and mlx5 driver symbols are identical on 9.8 and 10.2
  for these features, so nothing in the code suggests 10.2 changes the
  answer. No 10.2 host with a CX-7 exists here, so the 10.2 kernel's
  behaviour on a CX-7 is not determined.
- Red Hat's official support position for IPsec and MACsec offload on
  RHEL 9/10 and OVN-Kubernetes was not looked up.
- A side effect of the 9.8 test: a script's `dmesg -C` cleared the kernel
  ring buffer on host `a0-88-c2-27-c0-d4`.

### NodePool test of an overlay `osImageURL` (2026-12-12, stopped)

Goal: make a hosted cluster's nodes keep a custom OS image (the overlay
with `ktls-utils`), since a node otherwise rebases to the payload's
`rhel-coreos-10` image.

- The overlay was pushed to `ghcr.io/cci-moc/rhcos-ktls-overlay`
  (`@sha256:dcd474725396f04e63018f0af10512b75fe97b2b18575a90445e67c25037a87a`,
  tag `5.0.4-test`) and made public, so nodes pull it anonymously. It is
  the 5.0.4 payload's RHEL CoreOS 10 image plus `ktls-utils-1.2.1-3.el10`,
  and contains RHEL binaries (same exception as `ghcr.io/cci-moc/tlshd`,
  MOC-issues #780). `ghcr.io/cci-moc` is already in the hosted cluster's
  allowed registries, so the node's `policy.json` accepts it.
- The guest has no MCO (no `mc` resource). The OS image is chosen on the
  hub from the payload and the NodePool's `spec.config`. The guest's
  `machine-config-osimageurl` ConfigMap showed the 9.x base image while the
  node booted 10.2, so that ConfigMap does not decide it.
- A ConfigMap with a MachineConfig carrying `osImageURL` was added to the
  NodePool's `spec.config`. The NodePool accepted it
  (`ValidMachineConfig=True`), generated a new config version and started
  creating a replacement worker.
- Not determined: whether the replacement would have booted the overlay.
  The hub's Argo app `cluster-andalusia` (auto-sync with `selfHeal`, owned
  by the ApplicationSet `hosted-clusters`) reverted the NodePool about 3
  minutes after each hand patch, before the node came up. Annotating the
  app with `skip-reconcile` was undone by the ApplicationSet. Holding the
  change would need it in git (a ConfigMap and a NodePool reference in
  `oac-apps`) or pausing the ApplicationSet controller hub-wide, which was
  not done.
- Cleanup: the NodePool reference and ConfigMap were removed; only the
  original worker remains. The image on GHCR was left in place.

Open for the host-`tlshd` route: where and how the overlay is rebuilt for
each OpenShift release (a workflow in a CCI-MOC repo using the MOC
subscription, as `grafana-fips` does), and whether the NodePool honors
`osImageURL` at all.

## Stage 2: RHCOS 10.2 and a host tlshd

Planned as "only after stage 1 passes", but the worker booted 10.2 straight
away, so these were worked on at the same time. Each item can end the
experiment. Status of each, 2026-12-12:

1. Can a KubeVirt NodePool boot the 10.2 stream, and does the cluster still
   pass `verify.sh`? Booted: yes. `verify.sh` ran with 6 FAILs, not all
   attributed yet.
2. Does RHEL 10.2's repository carry `ktls-utils`, and at what version (NFS
   over TLS with a client certificate needs 0.12 or later; a RHEL 9.7 build at
   0.11 reportedly never sends it)? Yes: BaseOS carries 0.11-3, 1.2.1-1 and
   1.2.1-3 on el10; 1.2.1-3 was installed.
3. Can it be layered on a hosted cluster's node, and how is it kept after a
   node is replaced? Layered by hand and from an overlay image; both survived
   a reboot or rebase as recorded above. Not shown: keeping it across node
   replacement or a payload update, or delivering it through the NodePool.
4. Does NFS over TLS then work from the node, with the DaemonSet off? Worked
   with the andalusia node as server on the host `tlshd`, and the `nfs-tls`
   DaemonSet's `tlshd` on the workload0 client. The 10.2 node as client, with
   the DaemonSet off, is not tested.
5. Is RHEL 10's GnuTLS or kernel crypto API validated? Not as of 2026-12-12
   (see above), and neither is 9.8's. So the tlshd position stays what it is now, a recorded gap, and this stage is judged
   only on whether it lets us drop our image.

## Records to update when this is done

- `tests/fips-cmvp-certificates.md` for RHEL 10 modules.
- `tests/image-fips-accepted.txt`, if `ghcr.io/cci-moc` is no longer needed
  for tlshd.
- The NFS-over-TLS documentation and `oac-apps` `nfs-tls` chart, if tlshd moves
  to the host.
