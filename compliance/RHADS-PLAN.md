# RHADS on the compliance clusters: plan

*Drafted 2026-11-16. Findings behind it:
[tests/operator-fips-inventory.md](tests/operator-fips-inventory.md#rhads-explored-on-andalusia-2026-11-16).*

> **Superseded in part, 2026-12-03.** This was written when nothing was
> installed and no compliant hub existed. Trusted Artifact Signer, Quay and
> OpenShift Pipelines now run on `compliant-dev-infra` — **on the hub
> itself**, not on a hosted cluster as Track 2A describes. That placement is
> deliberate and temporary; see [Where RHADS actually runs](#where-rhads-actually-runs).

## What we are adding

Red Hat Advanced Developer Suite (software supply chain):

| Product | What it does | FIPS today |
|---|---|---|
| Trusted Artifact Signer (RHTAS) | Signs and verifies images and artifacts (Sigstore: Fulcio, Rekor, Trillian, TSA) | Flagged `true`; operator and all services pass check-payload |
| Trusted Profile Analyzer (RHTPA) | Stores SBOMs and VEX, reports CVEs | Flagged `false`; server (`trustd`, Rust, bundled aws-lc/ring) fails |
| Developer Hub (RHDH) | Developer portal (Backstage) | Flagged `false`; portal image fails (non-certified OpenSSL) |
| Enterprise Contract | Policy check that an image was built and signed as required | CLI and Tekton tasks, no operator; not scanned |

Alongside: OpenShift Pipelines (flagged `true`), which runs the build,
sign and verify flow.

We would not use Red Hat's installer (`tssc`). It always deploys its own
Keycloak and makes RHTAS and RHTPA trust only that, adds plain-text
PostgreSQL, a second ACS and Argo CD, and Automatic subscriptions. We
install the operators ourselves, against mocsso.

## The hub problem

andalusia is a hosted cluster on **oac-dev-infra**, and oac-dev-infra is not
FIPS and not a compliant hub. By our rule
([HUB-SPOKE.md](HUB-SPOKE.md#compliant-and-non-compliant-hubs)), a
non-compliant hub cannot have compliant workload clusters: andalusia's
control plane, etcd and audit logs live on oac-dev-infra. andalusia is
FIPS-built (`fips: true`, so its worker VM runs RHCOS in FIPS mode), not
compliant: it has none of a compliant hub's hardening, and its control
plane pods run on oac-dev-infra's non-FIPS nodes. RHADS on andalusia can
only ever be a functional test. No compliant hub is running today
(nist-dev-infra retired 2026-10-28).

That gives two tracks: try RHADS now where it does not matter, and get a
compliant cluster to put it on for real.

## Track 1: functional test on andalusia (now)

No compliance claim. Learns what RHADS needs and how it fits mocsso,
Pipelines and our registries. andalusia has room: one 64 vCPU / 128 GiB
worker, nearly idle, storage `kubevirt-csi-infra-default` (RWO).

1. **Check what andalusia already gets** from oac-dev-infra's placements
   (`all-managed-clusters` and others), so we do not collide with or get
   pruned by the hub's Argo CD.
2. **OIDC clients in mocsso** for RHTAS (Fulcio's issuer), RHTPA and RHDH.
   One moc-keycloak PR, like #64.
3. **RHTAS first**: the one FIPS-clean product, and on its own enough for
   signing. Securesign CR, Fulcio against mocsso, Routes through jetty's
   passthrough (#226). Sign and verify one image with `cosign`.
4. **Pipelines and Enterprise Contract**: a pipeline that builds, signs
   (Tekton Chains to RHTAS) and verifies with Enterprise Contract.
5. **RHTPA**: PostgreSQL with TLS (not the installer's `sslMode: disable`),
   OIDC against mocsso, import the SBOMs the pipeline makes.
6. **RHDH last**, and only if someone wants the portal: it is the least
   needed for supply chain security and fails FIPS.
7. Record what each step needed: Secrets, Routes, storage, egress, images
   and registries. That list becomes the oac-apps charts.

By hand on andalusia, removed afterwards. No changes to oac-apps until
Track 2 has a place to put them.

## Track 2: a compliant place to run it

Pick one. This is a team decision; the recommendation is A.

### A. Build the replacement compliant hub (recommended)

The plan already exists: [HUB-AND-CLUSTER-RUNBOOK.md](HUB-AND-CLUSTER-RUNBOOK.md) and
[nist-dev-infra/RUNBOOK.md](nist-dev-infra/RUNBOOK.md), the nist-dev-infra
replacement on new nodes. RHADS then goes on a hosted cluster of that hub,
built FIPS and hardened by the hub's charts like nist-dev-workload0 was.

- For: matches the hub-and-spoke design; the runbooks need their
  walk-through anyway; nothing existing changes role.
- Against: needs hardware of the right shape (runbook 3.1) and the
  week-scale prerequisites (DNS, realm, Keycloak client, AWS roles).
  Slowest.

### B. Make jetty compliant

jetty: 5 nodes (3 masters, 2 GPU workers), FIPS on, reinstalled
2026-10-28 without the compliance hardening. Two variants:

- **B1. jetty as a compliant standalone cluster.** Re-apply the hardening
  from the first engagement ([JETTY.md](JETTY.md)) and run RHADS on jetty
  itself. jetty is an ACM ManagedCluster and hive spoke of oac-dev-infra,
  a non-compliant hub, so it would have to be detached from it first.
  Quickest to a compliant cluster, but outside the hub design: a one-off
  to keep in step by hand.
- **B2. Build `compliant-dev-infra` with R440s as its control plane and
  three pool FC430s as its workers, from nist-dev-infra's configuration, with
  jetty's GPU nodes as its hypervisor.** The layout
  oac-dev-infra uses, as tzumainn proposed. jetty itself, a
  hive-installed spoke used directly as a hypervisor, is
  not kept: its three FC430s go back to the pool, and its two GPU nodes
  become a hosted cluster's workers.

- For: nist-dev-infra's configuration is still in every repo and is the
  template, copied under the new name; only three R440s are needed, none
  as compute; nothing about the result is a one-off.
- Against: jetty stops being oac-dev-infra's GPU hypervisor and test bed,
  and andalusia as built today goes with it. Agree it with tzumainn and
  larsks first.

#### B2 layout

```
compliant-dev-infra  compliant hub: 3 R440s control plane + 3 FC430s as workers
  runs the control planes of:
    compliant-dev-workload0  Agent hosted cluster (GPU hypervisor) on jetty's 2 SD665-N V3s (like oac-dev-workload1)
    andalusia       KubeVirt hosted cluster, GPU VMs on the hypervisor (like oac-dev-workload2)
```

| Role | Nodes |
|---|---|
| Hub control plane | 3 R440s |
| Hub workers | 3 FC430s from the pool, MOC-R4PAC10U31-S1D, -S3A, -S3B (2026-11-17). They run the hub's own components and both hosted control planes; each needs a second disk for LVM Storage (hosted etcd) |
| GPU hypervisor workers | jetty's 2 Lenovo SD665-N V3s (2 x EPYC 9754, 1.5 TiB, 4 x H100 each), booted from the hub's discovery ISO as Agents |

R440s `MOC-R440-U14` to `U16` (BMCs `10.3.10.114` to `.116`) are this
hub's control plane (tzumainn, 2026-11-17). No R440 is used as compute. The layout is
oac-prod-infra's (dedicated control plane plus workers), the only
standard hub; the dev hubs are compact, and compact under FIPS is what
failed on nist-dev-infra.

The hub is installed with all six nodes at once. jetty and andalusia,
only in use by this work, are taken down once the hub's ISO is made
(jetty is the FIPS node it is made on) and before the GPU hypervisor
cluster (runbook section 1). There is no GPU VM cluster until andalusia
is rebuilt.

#### B2 steps that differ from nist-dev-infra's build

The full procedure is [HUB-AND-CLUSTER-RUNBOOK.md](HUB-AND-CLUSTER-RUNBOOK.md)
(sections 0 to 2), following oac-apps `docs/infra-cluster-deployment.md`.
Section 0 lists what the new name changes in each repo.

- **oac-infra `hub-images/group_vars/compliant-dev-infra/vars.yml`:** a
  copy of nist-dev-infra's with the new cluster name, the R440s in place
  of the three FC830 masters (names, IPs, MACs, install disk serials, etcd
  disk WWNs), and a `workers:` list for the three workers, as oac-prod-infra's
  has. The base domain, networks, VIPs and `fips_enabled`
  stay.
- **Set `diskencryption_mode` to none.** Disk encryption is a recorded
  exception, as on the first build (MOC-issues #672). The R440s' TPMs
  are faulty (#670), and on the FC830s `tpmv2` with no working TPM
  installed unencrypted without saying so; make the exception explicit.
- **Network:** nist-dev-infra was on `10.20.18.0/23`. tzumainn believes
  the R440s are on that VLAN; confirm with whoever cabled them.
- **Core count: nothing to do.** An earlier version of this plan said to boot
  the control-plane R440s with `nr_cpus=40` if they had much more than about 40
  threads. Dropped: the cause of the failure behind that advice was never
  established, and the hardware it was seen on is being retired (MOC-issues
  #870, #851). The R440s have 48 CPUs, run uncapped on compliant-dev-infra and
  are steady. BUILD.md step 5 has the detail.
- **The runbook:** [HUB-AND-CLUSTER-RUNBOOK.md](HUB-AND-CLUSTER-RUNBOOK.md),
  drafted from nist-dev-infra's for oac-prod-infra's layout, with etcd encryption from
  install. nist-dev-infra's documents stay as the record of the first
  build.
- **OIDC:** new provider and roles in moc-aws, since the issuer URL has
  the cluster's name; `setup-oidc.sh` before the apply.
- **Hosted clusters in oac-apps:**
  `hosted-clusters/nist-dev-infra/nist-dev-workload0`, copied under
  `hosted-clusters/compliant-dev-infra/`,
  (an Agent cluster) is the starting point for the GPU hypervisor: change
  NIC names, node count and GPU settings. andalusia gets an entry under
  `hosted-clusters/compliant-dev-infra/`; its current one belongs to
  oac-dev-infra.
- **Two compliant hosted clusters, not one.** The hypervisor cluster is in
  scope: andalusia's VMs and their disks run on it.
- **GPU passthrough on an Agent hosted cluster is untested.** oac-apps
  #212 and #219 set it up on jetty as a spoke; oac-dev-workload1 is a
  hypervisor without GPUs.
- **Wipe every node first** (800-171 3.8.3). andalusia's VM disks and
  the test volumes are on the FlashBlade, not the nodes: delete them
  while jetty runs (runbook section 1).
- **andalusia is rebuilt, not moved:** a HostedCluster cannot change hubs.
- **jetty's records go afterwards:** `values/oac-dev-infra/jetty` in
  oac-apps, jetty's roles in moc-aws (#66), its records in moc-dns's
  `int.massopen.cloud` zone, and the ManagedCluster and hive
  ClusterDeployment on oac-dev-infra.

### C. Wait

Keep Track 1 only, and put RHADS on the first compliant hub whenever one
exists. Costs nothing; delays the compliance answer.

## Where RHADS actually runs

As of 2026-12-03, on `compliant-dev-infra`, the hub:

| | |
| --- | --- |
| Trusted Artifact Signer | `Securesign/securesign` Ready; Fulcio, Rekor, Trillian, CTlog, TUF, console. `rhtas-operator.v1.5.1` |
| Quay | `moc-quay` v5.0.0, `registry.apps.compliant-dev-infra...` |
| OpenShift Pipelines | `openshift-pipelines-operator-rh.v1.24.4` |
| RHTPA, RHDH | not installed; both flagged `fips-compliant: false` and both fail the image scan (see the table above), and T-18 would reject them without a recorded decision. Neither is needed for signing. RHDH was installed by hand on andalusia on 2026-12-10 and removed again: it ran in FIPS mode on the system OpenSSL, and sign-in through MOC SSO worked ([results](tests/operator-fips-compliant-dev-2026-12-10.md)); RHTPA was not tried |

And, since later the same day, a second instance on
`compliant-dev-workload0`, the spoke: its own Trusted Artifact Signer with
its own trust root, and its own Pipelines with Chains pointed at it. Quay
stays on the hub. See [Signing on the spoke](#signing-on-the-spoke-2026-12-03).

Track 2A says RHADS goes on a *hosted cluster* of the compliant hub. It is
on the hub. Recording the gap rather than quietly leaving the plan and the
cluster disagreeing.

### Why that is not where it should end up

Independently of what this plan says, a hub is the wrong home for
tenant-facing services. [HUB-SPOKE.md](HUB-SPOKE.md#2-the-hub-is-in-the-boundary)
has the compliance argument: the hub holds every workload cluster's etcd,
its encryption key, its audit log and its admin kubeconfig, and runs ACM and
Argo CD with write access everywhere, so its access model is a small
hub-admin group and no tenant access at all. A signing service, a container
registry and a build pipeline are tenant-facing by definition.

The operational arguments stand on their own:

- **Blast radius, demonstrated.** On 2026-12-02 the four Ingress objects the
  rhtas-operator creates deadlocked with a hub-wide ACM policy and left the
  hub's ingress reloading every five seconds for 38 hours
  ([ROUTER-RELOAD-ISSUE.md](ROUTER-RELOAD-ISSUE.md)). A workload on a spoke
  could not have reached the hub's router.
- **Upgrade coupling.** Every hosted control plane rides on a hub upgrade,
  which makes it the riskiest change there is. Each extra operator is one
  more thing that has to be regression-tested before one.
- **Noisy neighbour.** Pipelines builds are bursty CPU; hosted-cluster etcd
  is latency-sensitive. They do not belong on the same nodes.
- **Credentials.** A registry attracts push and pull credentials from
  everywhere, and colocating that with cluster-admin control over every
  cluster reads badly in an incident review, dev or not.

### The complication worth knowing

A hosted cluster's control plane *runs on the hub*: its etcd, API server and
audit log are hub pods. Moving RHADS to a hosted cluster of
`compliant-dev-infra` therefore does not get it off the hub's hardware. What
it does buy is real — tenant users authenticate to the spoke's API rather
than the hub's, workloads run on spoke workers, ingress is the spoke's, and
a policy fight like the one above stays local — but the isolation is
partial, not clean. Anyone proposing the move should say which of those
properties they are buying.

### Why it has not moved

Not inertia. Moving Trusted Artifact Signer means migrating a signing trust
root: Fulcio's CA and Rekor's transparency log are not things to recreate
casually, and Quay holds registry data. That is a migration problem, not a
redeploy, and it has not been planned. `compliant-dev-workload0` now exists,
so the "nowhere to put it" constraint that applied in November has gone.

This is a dev cluster with no CUI or ePHI on it, so nothing here is a live
compliance finding. It is a rehearsal that currently rehearses the wrong
shape, which matters because the practice built in dev is the one that
ships.

### Signing on the spoke (2026-12-03)

Running and proven, except from a pipeline. One blocker left, below.

| step | state |
| --- | --- |
| Values for `compliant-dev-workload0` (its own SA issuer, its own route hostnames for Chains) | done, fork `rhads-signing` `5cfaf3d` |
| Argo app `compliant-dev-workload0-rhtas`, destination the spoke through the ACM cluster-proxy | done, Synced |
| Chart creates the volumes it names | done, `107b618` -- see below |
| `Securesign` Ready on the spoke | **done**; Fulcio, Rekor, Trillian, CTlog and TUF all Running, the three volumes Bound on `pure-fb-nfsv4` |
| `compliant-dev-workload0-pipelines` app | **done**; `openshift-pipelines-operator-rh.v1.24.4` installed, `TektonChain` v0.29.9 Ready, `chains-config` carries this cluster's Fulcio, Rekor and TUF URLs and its SA issuer |
| `cosign` sign and verify against the new Fulcio and Rekor | **done**, as a blob -- see below |
| A pipeline whose image Chains signs | **blocked** on the route allowlist, below; the pipeline itself runs and pushes |
| Delete `hub-rhtas-test` and `hub-pipelines-test` | **not planned.** Ben wants hub *and* spoke; the hub instance stays |

Nothing is broken by stopping here: the hub instance is untouched and still
running, and the spoke instance is additional.

**Signing works, shown end to end.** From a pod on the spoke, against the
services directly:

- Fulcio issued a certificate for `system:serviceaccount:trusted-artifact-signer:default`
  on a token minted with audience `sigstore`. Its SAN is
  `URI:https://kubernetes.io/namespaces/trusted-artifact-signer/serviceaccounts/default`
  and its issuer is `O = Massachusetts Open Cloud, CN = fulcio-server-trusted-artifact-signer.apps.compliant-dev-workload0...`,
  so the chart's `organizationName` and this cluster's own SA issuer are
  both in the certificate rather than the hub's.
- Rekor logged it at **index 0**: a fresh transparency log, which is what a
  fresh trust root should look like.
- `cosign verify-blob` against the TUF root returned `Verified OK`, and
  returned `invalid signature` after one byte was appended to the file.

That is the signing service proven. What is not proven is Tekton Chains
signing a build, because of this:

### The route allowlist blocks the signing routes (2026-12-03)

`platform-hardening`'s `routeAnnotations` puts
`haproxy.router.openshift.io/ip_whitelist: 10.20.0.0/16` on every route
outside `openshift-*` and `kube-*` on `compliant-dev-workload0`. That is the
network the cluster's ingress VIP sits on, not a network any client comes
from. Written when the cluster had no admitted route outside `openshift-*`,
it allowed nothing and blocked nothing. Trusted Artifact Signer's three
routes are the first it applies to, and it rejects:

- **people**: a laptop on the WireGuard VPN arrives from `10.208.0.0/23`
  (oac-infra `docs/vpn-access.md`), so `cosign` cannot reach Fulcio, Rekor
  or TUF from a workstation;
- **this cluster's own pods**: a pod that uses a route's public hostname
  arrives with its pod IP, `10.132.0.0/14` here. Tekton Chains signs to the
  Fulcio route by name, so it cannot sign at all until that is allowed.

Shown rather than argued: a new route in `trusted-artifact-signer` answered
`200`, and answered nothing a few seconds later once the ACM policy had put
the annotation on it. The hub has the rate limits but no allowlist, which is
why the hub instance never hit this.

haproxy rejects after the TLS handshake and sends nothing, so the symptom is
an empty reply or an EOF and it reads as a broken backend.

### Chains says `signed: true` when it has signed nothing (2026-12-03)

Found while confirming the above. A TaskRun in `signing-demo` on the spoke
copied `ubi9/ubi-micro` into the cluster's internal registry and reported
`IMAGE_URL` and `IMAGE_DIGEST`. Chains picked it up and the TaskRun came
back annotated:

    chains.tekton.dev/signed = true

Nothing was signed. The controller's log for that reconcile:

    warn  error configuring x509 signer: initialize tuf: Get "https://tuf-...": EOF
    info  Created payload of type in-toto for ... TaskRun signing-demo/signing-demo-ln7b5
    warn  No signer x509 configured for tekton
    info  Created payload of type simplesigning for ... TaskRun signing-demo/signing-demo-ln7b5
    warn  No signer x509 configured for oci

Rekor's `treeSize` stayed at **1**, the blob signed by hand earlier, so no
signature was made and none was logged. The signer could not be configured
because TUF is behind the blocked route; Chains built the payloads, had
nothing to sign them with, and marked the TaskRun done.

**The annotation is not evidence.** A pipeline that reports `signed: true`
proves only that Chains looked at it. Whatever gate we build -- Enterprise
Contract, an admission policy -- has to verify a signature against Fulcio
and Rekor, not read this annotation. Worth saying in the SSP: "builds are
signed" is a claim about verification, not about Chains being installed.

It also means the allowlist would have hidden itself. Had anyone taken the
annotation as proof, the spoke would have looked like it was signing from
the day Chains was installed.

**Fix:** add the VPN pool and the cluster's pod network to the allowlist --
`cidrs: 10.20.0.0/16 10.208.0.0/23 10.132.0.0/14` -- in
`values/compliant-dev-infra/local-cluster/platform-hardening.yaml`. Merged
as oac-apps #345 (`4a75e33`) on 2026-12-04 and on all five annotated routes
on the spoke by 13:43.

### It signs now (2026-12-04)

Re-run after the allowlist landed, same Task, in `signing-demo` on the
spoke. `signing/README.md` holds the Task and how to repeat it.

    routes from a VPN client   rekor 200   tuf 200   fulcio / 404 (no handler)
    Rekor treeSize             1 -> 3
    index 1                    dsse          (SLSA attestation)
    index 2                    hashedrekord  (signature)
    certificates               Issuer O = Massachusetts Open Cloud,
                               CN = the spoke's own Fulcio route
                               SAN URI:https://kubernetes.io/namespaces/
                                   openshift-pipelines/serviceaccounts/
                                   tekton-chains-controller
                               valid 18:43:26 to 18:53:26 UTC, ten minutes

The controller logged a complete TUF metadata set with the five expected
targets, then `Signing with fulcio ...`, then an upload per payload. The
TaskRun also gained `chains.tekton.dev/transparency`, which the 2026-12-03
run did not have.

**So `transparency` is the annotation to read, not `signed`.** It is written
only when an entry was really uploaded. Any gate we build should verify a
signature against Fulcio and Rekor rather than trust either annotation, but
if something has to read an annotation, read that one.

### And it verifies, if the client is told where the log is (2026-12-04)

Asked straight after, from a pod on the cluster, since the image sits in
the internal registry. `signing/cosign-verify-pod.yaml` and
`signing/cosign-verify.sh`, with RHTAS 1.5.1's cosign (v3.0.4, which
announces FIPS 140-3 mode on startup).

    cosign verify --rekor-url <this cluster's Rekor>    PASS
    cosign verify, no --rekor-url                        FAIL, "signature not
                                                         found in transparency log"
    cosign verify --insecure-ignore-tlog                 PASS
    cosign verify-attestation --type slsaprovenance      PASS without --rekor-url

The signature and the Fulcio certificate are sound either way and the entry
is in the log, so **MOC-issues #849's failure was the client looking in the
wrong log**, first because ours was empty, and then because an image
signature check does not pick up our Rekor from `cosign initialize` alone.
The attestation does.

That is the sharp end for enforcement: anything that checks image
signatures has to be configured with this cluster's Rekor URL, or it
rejects good images with an error that reads like a forgery. And a pass
only means *somebody* signed -- `--certificate-identity` and
`--certificate-oidc-issuer` are what make it mean Chains on this cluster.
Both are in the pass output as `Certificate subject` and
`Certificate issuer URL`.

What is still open in #849: what does the enforcing (Enterprise Contract,
an admission policy), where it gets the Rekor URL and identity, and what
happens to a workload that fails. Nothing enforces anything today.

This also explains an earlier note. [GRAFANA-FIPS-IMAGE.md](GRAFANA-FIPS-IMAGE.md)
recorded on 2026-11-25 that a request to the Grafana route "did not answer
within the timeout from a laptop on the VPN" and left the oauth-proxy's HTTP
path unverified. It was the allowlist, on the same cluster, for the same
reason.

**A chart bug the move exposed.** Naming a pvc in the Securesign CR switches
the operator from creating that volume to looking for one by that name, so on
a cluster where it does not exist nothing creates it. `trillian-db` sat
Pending on `persistentvolumeclaim "trillian-mysql" not found`, Rekor and TUF
never initialised, and `Securesign` reported only `Ready=False Pending` with
no hint that storage was the reason. The names cannot be dropped -- they are
what makes a rebuild reuse the surviving volume rather than fail on
`accessModes is immutable when a PVC name is not specified` -- so the chart
now creates them, with `Delete=false` where `retain: true`. This was
invisible on the hub, whose volumes an earlier unnamed deploy had already
created. One cluster is not proof that a chart works.

**Ben's view, 2026-12-03:** RHADS should end up on hub *and* spoke, and the
hub is the better place to start because it covers the most use cases. That
is not settled here. It is worth noting that the spoke path is the half
nobody had proven -- the hub ran it for a day -- and proving it is what found
the volume bug.

## Track 3: what compliance needs from RHADS, wherever it runs

Each becomes an item in the SSP or a POA&M entry.

| Item | Control | Plan |
|---|---|---|
| RHTPA server not a FIPS build | SC-13 | Ask Red Hat for plans; POA&M, or leave RHTPA out until fixed |
| RHDH portal's OpenSSL not on the certified list (it fails the image scan) | SC-13 | Same; or leave RHDH out (not needed for signing). The portal itself ran in FIPS mode and signed users in through MOC SSO when tried on 2026-12-10, so the gap is the missing vendor claim and plugin crypto, not a failure to run ([results](tests/operator-fips-compliant-dev-2026-12-10.md)) |
| RHTPA operator scan inconclusive | SC-13 | Ask Red Hat; rescan with a newer check-payload |
| Enterprise Contract images not scanned | SC-13 | Scan the task images during Track 1 |
| One identity provider | AC-2, IA-2 | mocsso for everything; no second Keycloak. But mocsso is not FIPS, from its configuration (see [The identity provider](#the-identity-provider-2026-12-10)); if that has to change, this row changes with it |
| Database traffic | SC-8 | TLS to PostgreSQL for RHTPA (and RHDH) |
| Operator updates | CM-3, SI-2 | Manual install plans, as for the other operators ([PATCHING.md](PATCHING.md)) |
| Registries | CM-7 | All images from `registry.redhat.io`; check nothing pulls from quay.io or GitHub at run time |
| T-18 | | Add RHDH and RHTPA to [operator-fips-accepted.txt](tests/operator-fips-accepted.txt) only with a recorded decision |

## The identity provider (2026-12-10)

Sign-in works through mocsso (`sso.massopen.cloud`, realm `moc`), but
the identity provider itself is not FIPS. This section records what the
configuration says and what has not been checked live.

**From the configuration** (read on 2026-12-11; Lars pointed at the
repositories). Three CCI-MOC repositories hold it:

| Layer | Repository | What it says |
|---|---|---|
| EKS cluster and nodes | `moc-aws`, `aws-moc-services-eks/eks.tf` | Managed node group `ami_type = "AL2023_x86_64_STANDARD"`; the launch template's NodeConfig sets only `maxPods`. No FIPS setting anywhere in the directory. |
| What runs on it | `moc-services-config`, `base/keycloak` and `overlays/aws/keycloak` | The upstream Keycloak operator manifests at 26.7.5, a plain `Keycloak` CR (two instances, Postgres), no FIPS options and no RHBK image. An ALB (`className: alb`) with an ACM certificate and **no `ssl-policy` annotation**, so the controller's default policy applies. |
| Realm, clients, identity providers | `moc-keycloak` | Terraform for the realms, clients, CILogon and GitHub providers. Nothing about how Keycloak runs. |

So all four layers are not FIPS: the node OS, Keycloak's crypto, the
load balancer's TLS policy, and the module. That agrees with the probe
below.

**Probed from outside** (TLS only; nothing on a cluster touched):
TLS 1.0 and 1.1 refused; TLS 1.2 accepted with `ECDHE-RSA-AES128-GCM-SHA256`
and the AES-256 GCM suite; RC4, 3DES and ChaCha20 refused. Static-RSA and
CBC suites (`AES128-SHA`, `ECDHE-RSA-AES128-SHA`) are also accepted:
approved algorithms, but weaker than a FIPS-oriented policy would allow,
and what the ALB's default policy would give. Certificate is RSA 2048 /
SHA-256 from Amazon, so TLS ends at the ALB. The realm publishes one
signing key, RS256. No TLS 1.3 handshake from the probe; not confirmed
either way.

**Not checked live.** The repositories are what is meant to be deployed.
The running ALB policy, the actual node AMI and any drift from the
repositories have not been looked at; Lars offered AWS access for that
(2026-12-11), not taken up.

**What the cluster side is**: OpenShift, RHACS and RHDH verify the token
and make the TLS connection with FIPS-mode crypto. The non-FIPS part, if
it is one, is the IdP signing tokens and AWS terminating its TLS. If the
control set puts the IdP outside the boundary, document mocsso as an
external, non-FIPS interconnection (the RHDH result is already worded as
working but non-compliant).

### Where it runs

On AWS, as mocsso does today. That is a constraint, not an open question.
A FIPS Keycloak there needs:

- **Nodes:** a FIPS node image. EKS has a Bottlerocket FIPS AMI type;
  AL2023 can be put in FIPS mode through the launch template. The current
  node group (`moc-aws`, `aws-moc-services-eks/eks.tf`) does neither.
- **TLS:** a FIPS TLS policy on the ALB (`ssl-policy` annotation in
  `moc-services-config`, `overlays/aws/keycloak`). None is set now.
- **Keycloak:** FIPS mode, from Red Hat's
  [FIPS chapter](https://docs.redhat.com/en/documentation/red_hat_build_of_keycloak/26.6/html/server_configuration_guide/fips-).
  The host must be FIPS-mode; a container inherits that, so it runs on a
  FIPS node and bare metal or a VM is not required (section 18.7). Build
  an image from the RHBK one with the BouncyCastle FIPS jars (not shipped
  with RHBK; downloaded separately; OpenJDK 21 recommended) and a BCFKS
  keystore, then `kc.sh build --features=fips --fips-mode=strict`. Strict
  mode needs RSA keys of 2048 bits or more, client secrets of 14
  characters or more, certificates with a SAN, and disables Kerberos.
- **Migrating an existing realm** (section 18.8): the default password
  hash since Keycloak 25 is argon2, which FIPS does not support, so users
  hashed that way must reset their passwords after the move unless the
  realm used `pbkdf2-sha512` from the start. That is a cost of converting
  the existing mocsso realm that a fresh FIPS realm does not have.
- **Changes** go through PRs to `moc-aws` and `moc-services-config`, and
  realm configuration through `moc-keycloak`.

One FIPS IdP can serve compliant and non-compliant clusters; FIPS mode
restricts the IdP, not its clients. The reverse does not hold.

### One IdP or two

| | One FIPS IdP for both | Separate compliant and non-compliant IdPs |
|---|---|---|
| For | One identity per person, one place to offboard, no brokering. The stricter IdP works for the less strict clients. | The compliant IdP stays small: few users, a short admin list, a small audit scope. The existing mocsso is untouched. |
| Against | The whole IdP and everyone who administers it is inside the compliant boundary. FIPS-mode Keycloak's limits (BCFKS, 14+ character passwords, no EdDSA) apply to every user. Converting the shared mocsso affects everyone who logs in. | Two services to run and patch, two identities per person. Brokering one to the other puts the non-FIPS IdP back in the login path, so it does not settle the compliance question. |

FIPS alone does not force a split. The reasons to split are scope and
ownership: who may administer it, what an audit covers, and not wanting
to convert a shared service.

AWS draws the same line differently (from memory; check AWS's current
documentation). Commercial AWS with FIPS endpoints is the same account
and the same login; only the API hostname changes. GovCloud is a separate
partition with its own accounts, credentials and sign-in, but that split
is about US-persons and data-residency rules as much as FIPS. For a FIPS
question on a dev system, the commercial case is the closer fit.

### Does the identity provider need FIPS at all

Mallory raised this on 2026-12-11. NIST 800-171r2 control 3.13.11 reads
"Employ FIPS-validated cryptography when used to protect the
confidentiality of CUI", so it applies where CUI is protected. Her view
is that an IdP most likely handles Security Protection Data (SPD), not
CUI, and that FIPS for it is therefore not a given. She also notes that
800-53 reads differently, and that doing this by January would displace
other work.

What the DoD CMMC Level 2 Scoping Guide (v2.13) says:

- Security Protection Assets are "assessed against Level 2 security
  requirements that are relevant to the capabilities provided" (p. 5),
  where CUI Assets are assessed against all requirements.
- SPD is "security-relevant information which, if disclosed, could aid an
  attacker in the compromise of the system" (p. 5). It lists
  configuration data, logs, configuration and vulnerability status, and
  "passwords that grant access to the in-scope environment". An IdP's
  data fits that list.
- A provider that holds SPD is inside the assessment scope, assessed as a
  Security Protection Asset (pp. 9, 11). SPD-only means in scope with
  fewer requirements, not out of scope.

What it does not say: it never mentions identity providers, FIPS,
cryptography or 3.13.11. Calling an IdP an SPA, and treating 3.13.11 as
not relevant to one, are readings, and the assessor decides. Her points
that token signing falls under 3.13.8 and that a session carrying
CUI-derived attributes is in scope for 3.13.11 are not in the guide and
are not checked here.

So the question to settle before any proof of concept is whether the IdP
carries CUI or CUI-derived attributes, and whether the assessor accepts
3.13.11 as not applicable to an SPA. Passwords are SPD by the guide's own
definition, so how they are protected stays in scope either way.

**Status (2026-12-11):** decision deferred until after 15 January 2027;
the options and the offer of a proof of concept are recorded in
[MOC-issues #899](https://github.com/CCI-MOC/MOC-issues/issues/899).

**Approach (Jason, 2026-12-11):** if a proof of concept is wanted, stand
up a FIPS IdP on AWS alongside mocsso, see how it behaves, and discuss
migrating the existing provider afterwards, so nothing in place is
disturbed. No proof of concept has been started.

## Open questions

- **Who wants RHADS, and which parts?** If the need is signed images,
  RHTAS plus Pipelines and Enterprise Contract covers it, and both FIPS
  gaps (RHTPA, RHDH) drop out.
- **Red Hat:** FIPS plans for RHTPA and RHDH; is RHTAS with an external
  Keycloak (mocsso) supported; is RHADS supported on hosted control planes.
- **Hardware** for option A, and when.
- **Does the IdP have to be FIPS**, and is it inside the boundary? Then: one provider or two, and who operates it (mocsso's node OS, Keycloak and ALB policy are known not to be FIPS; see the section). Deferred to after 15 January 2027.
- **Moving RHADS off the hub:** what migrating Fulcio's CA and Rekor's log
  actually involves, and whether a hosted cluster of the same hub buys
  enough to be worth it.
- **jetty's future role** if option B: hypervisor and GPU test bed, or
  compliant cluster.
