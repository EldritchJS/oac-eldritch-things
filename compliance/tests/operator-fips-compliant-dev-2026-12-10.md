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
| packageserver | none | n/a | n/a | Yes, 2026-12-10: OLM's release-payload image (shared with `olm-operator` and `catalog-operator`). All binaries pass except `/usr/bin/cpb` (go binary is not CGO_ENABLED) | Part of OLM, shipped with OpenShift; no catalog flag to set. One helper binary fails our scan; Red Hat's own release check may except it, which we cannot see |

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
| OLM (`ocp-v4.0-art-dev@sha256:4f19bd32…`: packageserver, olm-operator, catalog-operator) | All binaries pass except `/usr/bin/cpb`: go binary is not CGO_ENABLED |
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

## Developer Hub, run on andalusia (2026-12-10)

A short hand install on andalusia (FIPS, kernel `fips_enabled=1`) to see
whether RHDH behaves like Grafana: it runs. Removed afterwards (see the end of
this section).

- The operator `rhdh-operator.v2.1.0` (channel `fast-2.1`, flagged `false`)
  installed from the default catalog, and a default `Backstage` instance came
  up: the portal pod 2/2 Running, all plugins initialised, its Postgres
  (`rhel10/postgresql-18`) running.
- Inside the portal container, Node v24.21.0 reports `getFips() = 1` on OpenSSL
  3.5.8, and Node links the **system** OpenSSL (`node_shared_openssl` is true;
  `libcrypto.so.3` and `libssl.so.3` from `/lib64`). So the earlier suggestion
  that the scan failure was Node's bundled OpenSSL was wrong for 2.1.0: the
  portal runs against the OS's OpenSSL in FIPS mode. What the scanner objected
  to is that the image's OpenSSL is not on the certified list. We did not
  establish which certificate, if any, covers that OpenSSL build.
- Sign-in through MOC SSO was tested on 2026-12-10 and works; see below. Other functions were not tested.

### Plugins

The default instance loaded 23 dynamic plugins.

- No plugin ships `libcrypto` or `libssl`. The only native modules in the
  plugins are two Skia canvas binaries (graphics) in the intelligent-assistant
  plugin.
- Plugins run in Node's process, so anything using Node's `crypto` gets the
  system OpenSSL in FIPS mode.
- Some plugin dependencies implement crypto in JavaScript, outside any FIPS
  module: the techdocs backend carries `tweetnacl`, `bcrypt-pbkdf` and `ssh2`
  (git over SSH). Whether that matters depends on the code paths in use; we did
  not trace them.
- check-payload inspects binaries, so JavaScript plugins are invisible to our
  scan. This was an inspection, not a scan.
- The portal logged "Installation feature is disabled under
  `extensions.installation.enabled`": users cannot install plugins from the UI,
  so plugins come only from the Backstage configuration.
- The plugins were pulled from `registry.access.redhat.com` at startup.

What this suggests, not decided: a curated list of approved plugins, as with
operators. Each entry would be a Red Hat plugin image pinned by digest, reviewed
for native binaries, bundled crypto libraries and JavaScript crypto on active
code paths (CM-7, CM-11), served from our own registry rather than at startup
from the Red Hat registry (#848). The default set is a starting point; anything
added later can carry different dependencies.

### What RHDH lacks, how we know, and what could help

What works: RHDH 2.1.0 starts and runs on a FIPS cluster, and the portal's
Node runs in FIPS mode against the system OpenSSL. What it lacks:

| Gap | How we determined it | Status |
| --- | --- | --- |
| **No vendor FIPS claim.** The operator's CSV says `fips-compliant: false`. | Read from the catalog CSVs on andalusia on 2026-11-16: false on every channel, 1.1 to 2.1. Read again from the installed `rhdh-operator.v2.1.0` on 2026-12-10. | Red Hat makes no claim that RHDH is supported under FIPS. We have not asked, and have found no statement either way. |
| **The portal image's OpenSSL is not on the certified list.** `rhdh-hub-rhel10` fails check-payload ("no FIPS-certified OpenSSL in the image"); the Go binary in it has the FIPS module compiled in but not turned on. | check-payload run with `fips-image-scan.sh` on the images in the operator's `relatedImages`, on 2026-11-16 (RHDH 2.1.0). The operator image and the RHDH Postgres image pass. | Not rescanned on 2026-12-10. What the scanner objected to is that the image's OpenSSL is not a certified build; which certificate, if any, covers it was not established. |
| **Plugin crypto is not assessed.** Some plugin dependencies implement crypto in JavaScript (`tweetnacl`, `bcrypt-pbkdf`, `ssh2` in techdocs), outside any FIPS module. | Inspection of the 23 plugins in a running instance on 2026-12-10: no bundled `libcrypto` or `libssl`, only two graphics `.node` files, JavaScript crypto packages found by name. check-payload cannot see JavaScript. | Which code paths are active was not traced. |

What was and was not tested: the hand install on 2026-12-10 checked that the
operator and portal start, that Node reports `getFips() = 1`, that Node links
the system OpenSSL (`node_shared_openssl`, `ldd`), and which plugins and native
modules are present. The checks below, run the same day, add the portal's crypto,
TLS and sign-in. Plugins beyond the default 23, and any real use, were not
tested.

**Crypto and TLS inside the portal's Node process** (`getFips() = 1`). Worked:
SHA-256, HMAC-SHA256, AES-256-GCM, AES-128-CBC, PBKDF2, random bytes, ES256 and
RS256 signing and verification, and HTTPS to api.github.com,
registry.access.redhat.com and MOC SSO's OpenID discovery endpoint. Refused by
FIPS mode, as expected: MD5, RSA 1024-bit keys, Ed25519 and scrypt. Backstage
never used any of those at startup or at idle. Anything that does use them
through Node's `crypto` would throw at the moment it runs; the likeliest case is
git over SSH with an Ed25519 key through `ssh2`, not exercised. The plugin
dependency `tweetnacl` signs without error because it is pure JavaScript and
does not touch OpenSSL, whether or not FIPS would allow the algorithm.

**Sign-in.** The guest provider first, then MOC SSO through the OIDC provider
(a Keycloak client, `moc-keycloak` #79 and #80). Both completed: the portal
issued a token for the signed-in user, signed with **ES256** (P-256), published
through its JWKS, and a tampered token was rejected. No log line mentioned FIPS,
OpenSSL or an unsupported operation. What did not work first time was not
crypto: Keycloak refused the request because the client lacked the `email`
scope that Backstage always asks for (`invalid_scope`, fixed in #80), and the
browser popup failed to hand the result back until the portal used full-page
redirect sign-in (`auth.enableExperimentalRedirectFlow`). In RHDH 2.1 a plugin is
switched on with `disabled: false`, not `enabled: true`: the latter quietly left
the guest plugin off.

So login is no longer an open question. The open gaps are the missing vendor
claim, the portal image's OpenSSL, and plugin crypto.

What could ameliorate it, in rough order of effort:

1. **Ask Red Hat** whether RHDH is supported under FIPS and whether the CSV flag
   is planned to change. This is the cheapest step and the only way to turn the
   missing claim into a statement.
2. **Establish what covers the portal image's OpenSSL.** If it is the RHEL
   build whose validation is in process, as on our nodes, the scan objection may
   come down to certificate currency, which we already record for the nodes. If
   it is something else, that is a different answer.
3. **Curate plugins.** Approved plugins only, each a Red Hat plugin image pinned
   by digest, reviewed for native binaries, bundled crypto and JavaScript crypto
   on active code paths, and served from our own registry instead of the Red Hat
   registry at startup (#848). Keep `extensions.installation.enabled` off, which
   is the default, so plugins cannot be added from the UI. Prefer HTTPS to SSH
   for git access so `ssh2` is not on the active path.
4. **Keep a runtime check.** Assert `getFips() = 1` in the portal container as
   part of any RHDH deployment, so a build that stops running in FIPS mode is
   noticed.
5. **Record a decision if it is kept.** Add `rhdh-operator` to
   `operator-fips-accepted.txt` with the reason, and a POA&M item: does it
   handle CUI or PHI, and does its crypto protect that data? ([the options](operator-fips-inventory.md#deciding-each-one).)
6. **Leave it out.** Signing is covered by RHTAS with Pipelines and Enterprise
   Contract, so nothing depends on RHDH. This is the current position.

Cleanup: the test lived in the `rhdh-operator` and `rhdh-test` namespaces on
andalusia, created by hand and not in git. It was removed the same day: both
namespaces, the subscription and CSV, the two CRDs, three cluster roles and
the OLM operator object. A search afterwards found nothing named rhdh,
backstage or devhub on the cluster.

It was installed a second time later on 2026-12-10, in the same two namespaces,
for the crypto and sign-in checks above, and removed again the same way, with
nothing named rhdh or backstage left (namespaces, CRDs, cluster roles). The
Keycloak client it used, `rhdh-andalusia-test`, was added in `moc-keycloak`
#79 and #80; removing it is #81, which also destroys its Secrets Manager secret.

## Already on the accepted list

[operator-fips-accepted.txt](operator-fips-accepted.txt): cluster-observability-operator,
portworx-operator, gpu-operator-certified, patch-operator, group-sync-operator.
