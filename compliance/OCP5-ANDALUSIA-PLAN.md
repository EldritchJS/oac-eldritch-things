# OpenShift 5 on andalusia

Plan for taking `andalusia`, the KubeVirt hosted cluster on the
compliant-dev-infra hub, from OpenShift 4.22 to 5.x as the first 5.x cluster.
Written 2026-12-11. Nothing here has been run on the clusters yet; what was
checked is marked as checked.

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
- **The hub cannot host 5.x yet.** Its HyperShift operator (MCE 2.17.5)
  supports hosted clusters up to 4.22.
- **MCE 5.0.1 is in the hub's catalog,** channel `stable-5.0`, flagged
  `fips-compliant`, skip range `>=2.17.0-0 <5.0.1`, maximum OpenShift 5.1.
- **No operator blocks it.** Of 21 operators on the hub only MCE and ACM
  declare a maximum OpenShift version, and that is 5.0, for the hub's own
  platform.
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

## Not verified

- That MCE 5.0 hosts 5.0 hosted clusters on KubeVirt. Almost certainly, since
  the HyperShift operator ships in MCE, but no page I could read says so. The
  hub's `supported-versions` ConfigMap will show it after the upgrade.
- That MCE 5.0 runs on a 4.22 hub (no minimum version in the CSV).
- How a KubeVirt NodePool selects the RHCOS 10.2 stream, if it can.
- Whether hosted clusters support rpm-ostree layering. Layering normally goes
  through the machine-config operator, and I found nothing official either way.
- The CMVP status of RHEL 10's GnuTLS and kernel crypto API. Our
  [CMVP record](tests/fips-cmvp-certificates.md) is for RHEL 9 (OpenSSL provider
  #4857; none for GnuTLS or the kernel API on 9.8). Check the Red Hat
  "Product compliance" FIPS page and the NIST CMVP database for "Red Hat
  Enterprise Linux 10".
- Whether the FIPS pieces we apply behave the same on 5.x. That is what the
  test is for.
- The Red Hat docs refuse automated fetches, so the 5.0 and MCE 5.0 release
  notes were not read.

## Stage 1: 5.0 on RHCOS 9.8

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

## Stage 2: RHCOS 10.2 and a host tlshd

Only after stage 1 passes. Each item can end the experiment.

1. Can a KubeVirt NodePool boot the 10.2 stream, and does the cluster still
   pass `verify.sh`?
2. Does RHEL 10.2's repository carry `ktls-utils`, and at what version (NFS
   over TLS with a client certificate needs 0.12 or later; a RHEL 9.7 build at
   0.11 reportedly never sends it)?
3. Can it be layered on a hosted cluster's node, and how is it kept after a
   node is replaced?
4. Does NFS over TLS then work from the node, with the DaemonSet off?
5. Is RHEL 10's GnuTLS or kernel crypto API validated? If not, the tlshd
   position stays what it is now, a recorded gap, and this stage is judged
   only on whether it lets us drop our image.

## Records to update when this is done

- `tests/fips-cmvp-certificates.md` for RHEL 10 modules.
- `tests/image-fips-accepted.txt`, if `ghcr.io/cci-moc` is no longer needed
  for tlshd.
- The NFS-over-TLS documentation and `oac-apps` `nfs-tls` chart, if tlshd moves
  to the host.
