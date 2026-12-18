# Transfer staging: what is here and why

The files the compliant-build procedure depends on, staged for a home in a
CCI-MOC repo. This directory is for deciding where things go; it is not meant
to become a repo as it stands.

## Layout: one block, `compliance/`

Everything is under `compliance/`, so the whole directory can be dropped into
one repo as a unit (the plan is `oac-infra` first, then moving pieces out to
`oac-apps` as needed).

What matters is which files depend on which:

| Group | Self-contained? | Consequence for moving |
|---|---|---|
| `compliance/tools/` | **Yes.** Each script needs only `oc`, `jq`, `curl`, `openssl` or Python with PyYAML. None reads another file in this directory. | Can go anywhere, one at a time, even to different repos. |
| `compliance/tests`, `lib`, `manifests`, `vms` | **Mostly.** `verify.sh` finds `lib/` and the accepted-exception lists and baselines through `VERIFY_LIB_DIR` and `VERIFY_DATA_DIR`, whose defaults are the layout here (`../lib`, and the `tests/` directory itself). | Keeping this layout needs no changes. To split it up, set the two variables (see `README-tests.md`). `manifests/` and `vms/` are named in messages and documents only, not read by code. |
| `compliance/docs/` | Documents only. They link to each other by file name, and to the scripts by path. | One folder, so links between documents still work. Links to scripts need updating once the scripts' homes are known. |

## Contents

### `compliance/tools/` (what a builder runs)

| File | Does |
|---|---|
| `bmc-node.sh` | Read and drive one node over its BMC (Redfish): status, inventory, boot an ISO, power. Refuses if the BMC is not the node you named. Lenovo-specific for virtual media. |
| `approve-node-csrs.sh` | Approve the CSRs of nodes you are adding, and only those. A compliance control, not a convenience: see its header. |
| `test-approve-node-csrs.sh` | Test for the above, with canned CSRs and no cluster. Moves with it. |
| `retire-workers.sh` | Retire hub workers in order: cordon, move etcd members, drain, delete. |
| `aide-reinit.sh` | Re-initialise AIDE (file integrity) one node at a time, after expected changes. |
| `check-node-lists.py` | Check a hub's three hand-kept node lists agree. Reads oac-infra and oac-apps checkouts. |

### `compliance/tests/` (the acceptance check)

| File | Does |
|---|---|
| `verify.sh` | The acceptance run for a hub or cluster. 36 tests, read-only. |
| `hub-preflight.sh` | Checks a hub's infrastructure (secrets, OIDC, Argo) before it is called built. |
| `gpu-switch-timing.sh` | The one mutating GPU test, run separately. |
| `*-accepted.txt` | What `verify.sh` treats as known and accepted: images, operators, monitoring, network policies, alert rules. Evidence, not code. |
| `baseline-*.txt` | Each cluster's accepted failure counts, from its first clean scan. |

### `compliance/lib/`, `manifests/`, `vms/`

| Path | Why it is here |
|---|---|
| `lib/tls-probe.py`, `lib/gpu-claims.py` | Called by `verify.sh` (TLS checks, GPU billing check). |
| `manifests/15-etcd-backup.yaml`, `20-file-integrity.yaml` | Named in `verify.sh`'s messages as the source of truth for those two components. Not read as files. |
| `vms/test-vm*.sh`, `vms/*.yaml` | VM function tests named by `verify.sh`. |
| `vms/gpu/` | The GPU test scripts the build documents call (`test-gpu-hosted-cluster.sh` for a VM-backed cluster). |

### `compliance/docs/` (the procedure)

Start with `BUILD-WITH-AUTOMATION.md`, then `BUILD-CHECKLIST.md`, then the
`STEPS-*` documents; `HUB-AND-CLUSTER-RUNBOOK.md` is the reference behind them.
`BUILD-REQUIREMENTS.md` lists what a build needs and has the earlier proposal
for where each file should go. The three `README-*.md` files were `README.md`
in `tests/`, `vms/` and `vms/gpu/`, renamed so they could share one folder.

## Not here, on purpose

A development tool, `oac-apps-precheck.sh`; `remediate.sh` and
`lib/select-remediations.py` (jetty-era, superseded by node-hardening
MachineConfigs in git); the plans, scan results and notes; the NFS-TLS document.

## Already in CCI-MOC, so nothing to move

`oac-infra`: `hub-images/` (including `build.sh` and `render-lvms-disk-mc.py`),
`wipe/`, `infra/update-agents.yaml`. `oac-apps`: `bootstrap/` (`setup-gitops.sh`,
`setup-oidc.sh`, `setup-acs.sh`, `verify-compliance-hub.sh`) and `scripts/`.

## Paths: assumed final home

Paths in the documents and script headers were rewritten for this layout
landing in **`oac-infra` as `compliance/`**: `compliance/tools/...`,
`compliance/tests/...`, `compliance/vms/...`, `$OAT/oac-infra/compliance/...`.
If it lands elsewhere, those are the strings to change. The checklist's "Set up
once" block asks only for checkouts of oac-apps and oac-infra.

Links between documents and to the staged scripts were re-pointed (the three
`README-*.md` files, which came from other directories, now link up with `../`).

## Known loose ends

- **Links cut, text kept.** About 38 links pointed at files that are not
  staged, so they were turned into plain text: `OPERATIONS.md`, `PATCHING.md`,
  `PRIVILEGED-WORKLOADS.md`, `HUB-SPOKE.md`, `PLAYBOOK.md`, `JETTY.md`,
  `RHADS-PLAN.md`, `SE-DEV-RENAME-PLAN.md`, `tests/operator-fips-inventory.md`,
  `tests/fips-cmvp-certificates.md`, `tests/operator-fips-compliant-dev-2026-12-10.md`,
  `compliant-dev-infra/RUNBOOK.md`, the `nist-dev-infra/` folder, `oac-apps/`,
  and the GPU `OPTIONS.md` and `memclear-record.md`. Add a file and re-link it,
  or leave the plain mention. The FIPS inventory is the most referenced.
- `verify.sh` has a comment pointing at `~/kubeadmin-<name>`.
- **Narrative mentions of retired clusters remain.** `BUILD.md`, `EXCEPTIONS.md`
  and the runbook still cite `nist-dev-infra` (a retired cluster) and the
  unstaged documents in running text and in the exceptions table's source
  column. The pointer lists were cut; the evidence in the text was not.
- People's names, the personal fork and the old repo name were removed from the
  staged files. Pull request numbers and `CCI-MOC` links remain.
