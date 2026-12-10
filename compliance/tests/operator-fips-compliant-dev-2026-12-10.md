# Operator FIPS status on compliant-dev (2026-12-10)

Which operators on the compliant-dev hub, workload0 and andalusia are not
flagged `fips-compliant: true`, what the images actually contain, and which
flags are wrong. Updates [operator-fips-inventory.md](operator-fips-inventory.md),
whose results (2026-11-05) were taken on jetty and oac-dev-infra, not here.

## Operators not flagged true

Read from each cluster's installed CSVs on 2026-12-10 (command in the
inventory, "What the flag means"). Every other installed operator is flagged
`true`; that is the vendor's claim, and we did not scan them.

| Operator | Hub | workload0 | andalusia | Image scan | Could the flag be true? |
| --- | --- | --- | --- | --- | --- |
| Cluster Observability 1.5.6 | false | false | false | **All 7 images pass** | **Yes. The images are FIPS builds; the CSV flag is wrong.** Correct it with the COO team |
| Portworx 26.5.0 | false | false | n/a | Fails: not CGO_ENABLED | No. Vendor gap; Pure's FIPS PX-CSI is tentatively 1H2027 |
| NVIDIA GPU Operator 26.7.3 | n/a | false | false | Fails: not CGO_ENABLED; device plugin missing FIPS symbols | Not with the public images. NVIDIA's FIPS builds need NVIDIA AI Enterprise, which MOC does not have |
| patch-operator 0.1.11 | none | none | n/a | Failed on 2026-11-05 (missing symbols); not rescanned | No. To be replaced with ACM policies |
| packageserver | none | n/a | n/a | not scanned | Part of OLM, covered by the platform |

group-sync-operator does not run on compliant clusters. The Grafana operator
was removed on 2026-11-10.

## How the images were checked

The scanner is Red Hat's [check-payload](https://github.com/openshift/check-payload),
the tool Red Hat runs on OpenShift's own release images. It inspects the
binaries in an image: whether each Go binary is built to use a FIPS module
(CGO enabled, or Go's own FIPS module turned on), and whether the image's
OpenSSL is the certified one. A pass means the image is built for FIPS. It
does not by itself mean the operator is validated or supported in FIPS mode.

[fips-image-scan.sh](fips-image-scan.sh) is ours, not Red Hat's: a wrapper
written in this repo on 2026-11-05. For each run it creates a throwaway
project on the cluster, starts a pod under `restricted-v2` (no root, no
podman), builds `check-payload` and `crane` from source inside it, unpacks
each image with `crane`, runs `check-payload scan local`, prints the report,
and deletes the project. It never runs on a laptop and changes the cluster
only by creating and deleting that project. For images on `registry.redhat.io`
and `registry.connect.redhat.com`, `FIPS_SCAN_PULL_SECRET=1` copies the
cluster's pull secret into the project for the run; it goes when the project
is deleted.

The scanner is shown to tell builds apart: `--control` builds one small Go
program three ways, and Red Hat's Go and upstream Go with Go's FIPS module on
both pass, while plain upstream Go fails
([results](operator-fips-inventory.md#what-the-images-contain-2026-11-05)).

## Image scans, 2026-12-10

Run on the hub, as two scans (one with the pull secret for the Red Hat
registries, one for public images), on the images running on the cluster
that day.

| Image | Result |
| --- | --- |
| COO `cluster-observability-rhel9-operator` | Pass |
| COO `logging-console-plugin-rhel9` | Pass |
| COO `monitoring-console-plugin-rhel9` | Pass |
| COO `obo-prometheus-operator-admission-webhook-rhel9` | Pass |
| COO `obo-prometheus-rhel9-operator` | Pass |
| COO `perses-rhel9-operator` | Pass |
| COO `perses-rhel9` | Pass |
| Portworx `openstorage-operator` (`/operator`, `/dryrun`, `/preflight`) | Fail: go binary is not CGO_ENABLED |
| Portworx `px-pure-csi-driver` 26.2.0 | Fail: not CGO_ENABLED |
| Portworx `px-pure-csi-attacher` 26.2.0 | Fail: not CGO_ENABLED |
| NVIDIA `gpu-operator` v26.7.3 (`gpu-operator`, `nvidia-validator`, `manage-crds`, `cleanup-gpuclusters`) | Fail: not CGO_ENABLED; busybox is not dynamically linked |
| NVIDIA `kubevirt-gpu-device-plugin` v1.6.1 | Fail: missing required symbols |
| MOC `pure-cosi` v0.2.0 | Pass (the 2026-11-05 OpenSSL failure is fixed) |
| MOC `cosi-sidecar` v0.2.0 | Pass (note: FIPS module compiled in, no build-time `fips140` default) |
| MOC `cosi-controller` v0.2.0 | Pass (same note) |

## Not covered by these scans

- NVIDIA's government-ready images (for example `gpu-driver-stig-fips`): never
  scanned. They need an NGC organization with NVIDIA AI Enterprise.
- Operators flagged `true`: not scanned. The flag is the vendor's claim.
- patch-operator and `k8s-driver-manager`: not rescanned on 2026-12-10.
- Portworx CSI sidecars from `registry.k8s.io` (upstream Go): scanned on
  2026-11-05, not rescanned.

## RHADS: why two products are not installed

Trusted Artifact Signer (RHTAS) is installed on the hub and on workload0: it
is flagged `true` and its images pass. Developer Hub (RHDH) and Trusted
Profile Analyzer (RHTPA) are not installed. Part of the reason is the flag:

| Product | Flag | Scan (2026-11-16, andalusia) |
| --- | --- | --- |
| RHDH 2.1.0 | false on every channel | Portal image fails: no FIPS-certified OpenSSL |
| RHTPA 3.1.1 | false | Server fails: Rust binary with bundled crypto (aws-lc, ring); operator scan inconclusive |

Neither is needed for signing, which RHTAS with Pipelines and Enterprise
Contract covers, so both dropped out of the plan ([RHADS-PLAN.md](../RHADS-PLAN.md)).
T-18 also fails any operator that is not flagged `true` and is not in
[operator-fips-accepted.txt](operator-fips-accepted.txt), so installing either
would need a recorded decision first. Red Hat's installer, `tssc`, would also
bring its own Keycloak (RHBK, flagged `false`), a second Argo CD and ACS; we
install operators directly instead. These scans were on RHDH 2.1.0 and RHTPA
3.1.1 and have not been rerun.

## Already on the accepted list

[operator-fips-accepted.txt](operator-fips-accepted.txt): cluster-observability-operator,
portworx-operator, gpu-operator-certified, patch-operator, group-sync-operator.
