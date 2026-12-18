# What the compliant builds need

> **Scope: compliant builds only.** This is for a compliant hub or cluster:
> FIPS, root disks encrypted over Tang, storage over TLS only, node hardening,
> and the compliance stack with its scans and `verify.sh`. It does not describe a
> standard hub or cluster. Steps that differ for one, such as leaving out the
> compliance marker or encryption, are not covered, and following these steps
> will turn the compliance parts on.

For [BUILD-CHECKLIST.md](BUILD-CHECKLIST.md) and
[BUILD-WITH-AUTOMATION.md](BUILD-WITH-AUTOMATION.md), written to help move
them out of this personal repo into CCI-MOC repos. Part 1 is what a person
doing a build needs. Part 2 is what the builds depend on that lives here.
Part 3 is what is tied to one machine. Part 4 is what needs deciding.

Facts here were read from the repos on 2026-12-18. **Where it says
"proposal", it is a suggestion, not a decision.**

## 1. What a builder needs

### Access

- [ ] GitHub: push to CCI-MOC `oac-apps`, `oac-infra`, `ansible-switches`; review by the people the repos name. `oac-apps` runs commitlint, so every commit needs a body. oac-apps's `CONTRIBUTING.md` asks contributors to write their own commit messages and PR descriptions even when using AI help, and to run `pre-commit install -t pre-commit -t commit-msg`. It states the 7-rules limits (50-character subject, 72-column body); CI (`.commitlintrc.js`) enforces the looser 60 and 75.
- [ ] AWS SSO profiles: one that can read and write the hub's Secrets Manager entries (`SM` in the checklist), one for the cluster operator role (`CO`, used by `setup-oidc.sh`), and the profile `build.sh` uses on the build host. Secrets Manager names the build uses: `hub-images/pull-secret`, `cluster/<hub>/sshkey` (`publicKey` and `privateKey`; ECDSA or RSA, not Ed25519, because of FIPS) and `cluster/<hub>/kubeadmin`.
- [ ] The BMC password file (`BMCPW`): `label: password` per line, one line per BMC network. Never printed, never committed. Who holds it is a question for Part 4.
- [ ] SSH to the FIPS build host (`BUILD_HOST`) with agent forwarding. The boot server (`BOOT_URL`) is only reachable through it, and the BMCs pull ISOs from that server. Access comes from a PR to `oac-infra` adding your keys under `people/<you>/ssh-keys` and `wireguard-keys`, with larsks as reviewer (`README.access.md`); the build host's login list is `builder/operators`, applied by `builder/sync-accounts.sh`. Internal addresses are reached over the MOC WireGuard VPN. The boot server is the "bastion": `build.sh` copies the ISO to its `/srv/boot`, which is group-writable by `wheel`.
- [ ] A network path to the BMCs (every BMC network, one line each in the password file), to the nodes, and to the hub APIs. Hub kubeconfigs are stored in Secrets Manager as `cluster/<hub>/kubeadmin`.
- [ ] A Red Hat pull secret whose account has the ACM and ACS entitlements, not only OpenShift's (runbook 4.11).
- [ ] Who to ask, in parallel, for the requests no tool makes (DNS and AWS roles in moc-aws, Keycloak clients in moc-keycloak, a FlashBlade realm in everpure-moc, switch ports in ansible-switches). The runbook's section 2 has the list.

### Software on the machine running the build

Found by searching the tools and tests; the first group is what they call.

- [ ] `oc`, `jq`, `helm`, `aws` (v2, with SSO), `curl`, `openssl`.
- [ ] `python3` with `PyYAML` (`check-node-lists.py`, `render-lvms-disk-mc.py`) and `Jinja2` (`render-lvms-disk-mc.py`).
- [ ] `ssh`, `scp`, and `dig` for the runbook's DNS checks.
- [ ] On the build host only, read from `hub-images/build.sh` and `hub-images/builder/Containerfile` (oac-infra, 2026-12-18). **On the host itself:** FIPS mode (`/proc/sys/crypto/fips_enabled` is 1, or the script refuses); `podman`, on a **subscribed RHEL 9** system, because the image build runs `dnf` against the full RHEL repos; the AWS CLI with an SSO session (`aws configure export-credentials`); `rsync` and `ssh` (to copy the ISO to the boot server, authenticated by your forwarded agent); `mktemp`. Network to `mirror.openshift.com`, `quay.io`, `registry.access.redhat.com`, AWS Secrets Manager and the boot server. **Inside the builder image, not on the host:** `openshift-install-fips` and `oc` (both at the release in `builder/release`, extracted from the release image with the pull secret), `ansible-core`, `ansible.utils` 5.1.2 and `netaddr`, `nmstate` (the installer's `nmstatectl` check), `jq`, `openssl`, `rsync`, `boto3`. **Not covered by build.sh:** `openshift-install agent wait-for install-complete` (step 13 of STEPS-HUB-BUILD.md) needs an `openshift-install` on whatever machine you run it from. **Checked on the build host, 2026-12-18:** it has no `openshift-install`, `openshift-install-fips`, `oc`, `ansible-playbook` or `nmstatectl` of its own (it has `podman`, `aws`, `rsync` and `jq`, FIPS on, RHEL 9.9). The builder image `localhost/hub-image-builder:4.22.22` is already built there and its `openshift-install-fips version` runs, so `wait-for` has to run from that image. The checkout is at `~/oac-infra` on the build host (`/home/builder/oac-infra` for the `builder` account), at the commit of 2026-12-15, **behind main**: pull it before a build.
- [ ] In the node's live environment the checklist uses `coreos-installer`, `lsblk`, `wipefs` and `blkdiscard`. I used all four there on U19-N02; I have not checked each against the image's package list.

### Repos, checked out side by side

- [ ] `$OAT/oac-apps`, `$OAT/oac-infra`, `$OAT/oac-eldritch-things`. The last is the one to remove from this list once Part 2 is done. The checklist's "Set up once" sets `OAT`.

### Information that must exist before a build

- [ ] Each node's BMC address and serial, its install-disk and LVM-disk WWNs, its switch ports, and its MAC. Today this is the hardware table in the docs and `vars.yml`; `check-node-lists.py` checks the three lists agree.
- [ ] The published wipe ISO on the boot server, and a fresh discovery ISO per hub (its download URL carries a token).

## 2. What the builds depend on that is in this repo

Everything the checklist calls with `$OAT/oac-eldritch-things/`:

| What | Files | Calls out to | Note |
|---|---|---|---|
| Node and BMC tools | `tools/bmc-node.sh`, `approve-node-csrs.sh`, `retire-workers.sh`, `aide-reinit.sh` | `oc`, `jq`, `curl` | Self-contained. No other file needed |
| List check | `tools/check-node-lists.py` | reads oac-infra and oac-apps | Defaults point at nothing: `--infra` and `--apps` are required arguments, and only its docstring example names `~/oat/...`; the build docs pass the paths explicitly |
| oac-apps pre-push check | `tools/oac-apps-precheck.sh` | oac-apps | Jason's own dev tool. No build needs it, and others need not use it, so it stays here |
| Acceptance checks | `compliance/tests/verify.sh`, `hub-preflight.sh` | `compliance/lib/` (`tls-probe.py`, `gpu-claims.py`), `compliance/manifests/`, `compliance/NFS-TLS.md`, `compliance/vms/` | **Not self-contained.** `verify.sh` reads siblings by relative path, so `tests/` cannot move alone |
| Accepted-exception lists | `compliance/tests/*-accepted.txt`, `baseline-*.txt` | read by `verify.sh` | Evidence, not code. These are what "known and accepted" means |
| The procedure | `compliance/HUB-AND-CLUSTER-RUNBOOK.md`, `BUILD.md`, `RUNBOOK-AUTOMATION.md` and the two build documents | none | The runbook links to 8 other documents here (`compliant-dev-infra/RUNBOOK.md`, `NFS-TLS.md`, `MONITORING-PLAN.md`, and others) |

Already in CCI-MOC, so nothing to move: `oac-infra` `hub-images/` (including
`build.sh` and `render-lvms-disk-mc.py`), `wipe/`, `infra/update-agents.yaml`;
`oac-apps` `bootstrap/` (`setup-gitops.sh`, `setup-oidc.sh`, `setup-acs.sh`,
`verify-compliance-hub.sh`) and `scripts/` (`pause-app-sync.sh`,
`resume-app-sync.sh`). My local `oac-apps` clone's `origin` is a personal fork,
with CCI-MOC as `upstream`; the merged PRs are on CCI-MOC.

### Proposal for where each goes

| Goes to | What | Why |
|---|---|---|
| `oac-infra` | `bmc-node.sh`, `retire-workers.sh`, `approve-node-csrs.sh`, `check-node-lists.py` | They act on nodes and on the node lists that `oac-infra` already holds. `oac-infra` already has `scripts/` and `docs/` |
| `oac-apps` | `aide-reinit.sh` | AIDE is an oac-apps compliance component |
| `oac-apps` `docs/` | the runbook, and the two build documents | `oac-apps` already has `docs/hub-cluster-deployment.md` and `workload-cluster-deployment.md`, and the runbook's own header points at the second. They would need merging with it, not dropping beside it |
| `oac-apps` or the harness | `verify.sh` and its siblings | The AI UAT harness (CCI-MOC/ai-uat-harness) is meant to replace `verify.sh`; every check fix is meant to go to both until then. Moving `verify.sh` is only worth it if the harness is not ready first |
| stays here | `oac-apps-precheck.sh`, baselines, exception lists, plans, scan results, the RHADS and rename plans | A personal dev tool, evidence and working notes, not part of the build |

## 3. Tied to one machine or one person

- [ ] `check-node-lists.py` defaults name `~/oat/...`.
- [ ] `verify.sh` has a comment pointing at `~/kubeadmin-<name>`, and reads `../lib`, `../manifests` by relative path.
- [ ] The runbook and plans name people and personal repos in places (reviewers, the fork). Needs a pass before it goes in a shared repo.
- [ ] The three build documents no longer hold addresses: the build host, the boot server and the BMC networks are variables or placeholders. The runbook and plans still name some, and they are MOC-internal, so check whether the target repo is meant to carry them. `oac-apps` `docs/` already has `firewall-rules.md` and `hardware-inventory-and-configuration.md`, so there is precedent.
- [ ] A search of the build documents, the runbook, `tools/`, `verify.sh` and `hub-preflight.sh` for password, token, key and AWS-key patterns found nothing on 2026-12-18. It is a pattern search, not a review, so have someone read them before they go in a shared repo.

## 4. To decide

1. **Where the procedure lives.** One runbook in `oac-apps` `docs/`, or in `oac-infra`, which holds the hardware, the boot media and the wipe? The hub procedure spans both. Precedent: `oac-apps` `docs/` already holds `hub-cluster-deployment.md` and `workload-cluster-deployment.md`. They are out of date (they link to `open-accelerator-infra` and `ai-ivp`, name `create_agent_install_media.yaml` rather than `build.sh`, and end in `??` placeholders), and oac-apps PR #344 (open, from 2026-12-03) is already trying to improve them.
2. **Who holds the BMC password file** and the AWS roles for a builder other than me, and how a new person gets them.
3. **`verify.sh` or the harness.** Move `verify.sh` with its siblings, wait for the harness, or both.
4. **The tools' home**: the proposal above, or all in one repo.
5. **The runbook and `oac-apps` `docs/`**: replace the overlap, or keep both with one pointing at the other.
6. **Review.** The runbook is about 2,300 lines. A single PR is hard to review; split by section, or by hub and cluster and worker.
7. **Whether the build documents move at all** until the three steps nobody has run for real (`setup-acs.sh`, `update-agents.yaml`, `render-lvms-disk-mc.py --apply`) have been.
