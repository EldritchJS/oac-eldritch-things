# Rehearsal: rebuild compliant-dev under its current names

Purpose: run the build automation for real, from a wipe to a verified hub,
workload0 and andalusia, and write down every step that needed a hand. The
findings go into the runbook, the step docs and the draft PRs (oac-infra #73 to
#76) before the January builds.

The names stay as they are: `compliant-dev-infra`, `compliant-dev-workload0`,
`andalusia`, and the `nist.int.massopen.cloud` zones. So nothing about the
se-dev rename has to be settled first, and none of its phases 1 to 4 are needed
([SE-DEV-RENAME-PLAN.md](SE-DEV-RENAME-PLAN.md)). That rename is a second
rebuild later, on automation that has already run once.

This is a plan, not a go-ahead. Nothing is torn down until it is given.

## What it proves

The steps that have never run for real, per RUNBOOK-AUTOMATION.md section 6:

- `setup-acs.sh` (A11, B7) and an ACS registration for a brand-new cluster
- `update-agents.yaml` for real (B5; only `--check` so far)
- `render-lvms-disk-mc.py --apply` (C3 on the hub, its plan has run)
- the USBGuard result of the A4 boot media
- the wipe on every node type, with a record (A2)

and the whole path end to end: A1 to A14 (hub), B1 to B8 (workload0), D1 to D8
(andalusia). It does not test the day-one requests to other teams (DNS, IAM,
Keycloak, FlashBlade realms), because the names are reused and those exist.

## What is reused and what is replaced

| Reused (outside the cluster) | Replaced (belongs to the cluster) |
| --- | --- |
| Route 53 zones and records, moc-aws roles and IAM users | Kubeconfigs and `cluster/compliant-dev-infra/kubeadmin` |
| The Keycloak clients | The cluster SSH key (`.../sshkey`) |
| FlashBlade realms | OIDC signing keys and the S3 OIDC documents |
| `tang.massopen.cloud` | The ACS init bundle or registration secret |
| oac-apps and oac-infra values | `etcd-backup-volume` in Secrets Manager (new volume names) |
| The hardware and its switch ports | COSI buckets of the old clusters |

This is the same scope as the first rebuild plan: the clusters and their
cluster-specific credentials go, the long-lived setup stays.

## Before anything is torn down

1. **The PRs.** The rebuild should run from `CCI-MOC/main`. #459 (Lars's review)
   is the one that is not merged; either it merges first, or the hub's
   `bootstrap` is pointed at the branch again and the log says so. The scripts
   in #73 and the docs in #74 to #76 are used from local checkouts.
2. **A hand-change sweep** of the hub, workload0 and andalusia
   (`oc get ... --show-managed-fields`, as in the 2026-12-08 sweep), so anything
   set by hand is in git. A hand-set value that is not in git is lost.
3. **A baseline to compare with.** `verify.sh` on all three, saved, plus the
   scan results and the versions in use (OpenShift 4.22.22, the ACM version,
   the operator versions).
4. **What to copy out** (the old hub's data is gone after the wipe):

   | Data | Where it is | Decision |
   | --- | --- | --- |
   | Compliance scan results | `compliance-results` bucket, `Retain` PVs in `openshift-compliance` | Copy out; this is evidence |
   | etcd backups of all three clusters | FlashBlade, `Retain` | Stay; note the volume names |
   | Quay images (`moc-quay` bucket) and Postgres | FlashBlade, `Delete` PVs | Decide: copy, or push again |
   | ACS Central database | `Delete` PV | Starts empty |
   | Loki, Thanos and Prometheus history | `Delete` PVs, buckets | Starts again |
   | andalusia's disks | FlashBlade, `Delete` | Rebuilt; nothing to keep |

5. **Wipe and its record.** Every reused node is wiped with a record (A2): the
   image from oac-infra #68, interim Clear. Hardware RAID off first. Pick a place
   for the records before the first wipe (#863, #942, #943). Hub masters use
   iDRAC; the hub's workers and the GPU nodes use XCC.
6. **Check the lists.** `scripts/check-node-lists.py compliant-dev-infra`, and
   confirm the inventory matches the hardware table in the rename plan. The
   FC430s are not part of it.
7. **The build host.** The FIPS build host (U01, `builder@10.2.0.99`) and the
   boot server are up, and an `aws sso login` works.
8. **Start the log.** One file, one line per step: id, what was run, whether it
   needed a hand, which doc to fix, how long it took.

The point of no return is the first wipe. Everything above is reversible.

## Order

Follow `BUILD-WITH-AUTOMATION.md`. In outline:

1. **Tear down in reverse:** andalusia, workload0, then the hub; or simply wipe
   all nodes, since the clusters are going. Delete the cluster-specific
   credentials listed above and the old COSI buckets only after the copy-out.
2. **Hub (A2 to A14):** wipe, install vars and the three node lists
   (`check-node-lists.py`), boot media on the build host (`build.sh`), boot and
   wait, `verify-compliance-hub.sh`, `setup-oidc.sh`, the hub's values, `setup-gitops.sh`
   and the bootstrap chart, `hub-preflight.sh` before any volume, `setup-acs.sh`,
   the etcd-backup volume (A12: `Retain` is now the class; the volume name into
   Secrets Manager is by hand), the node-hardening roll (by hand to merge and
   unpause) then `aide-reinit.sh`, scans and `verify.sh`.
3. **workload0 (B1 to B8):** only after the hub passes `verify.sh`. Wipe, boot
   from the hub's discovery ISO, `update-agents.yaml`, merge the hosted-clusters
   entry, `setup-acs.sh`, `verify.sh`. Then the GPU stack.
4. **andalusia (D1 to D8):** only after workload0 passes. Keep the GPU pool at
   zero until it is needed.

## What to expect to go wrong

Known from the earlier builds and the runbook's troubleshooting table: a Lenovo
BMC refusing the hub's Let's Encrypt certificate (mount the ISO through the XCC
console); AIDE failing on `keepalived.conf` and `Corefile` after nodes join;
a first `verify.sh` with the known failures (T-14 until a first backup runs, T-25,
the two known scan rules); the SecuredCluster tainting again. These are not
findings unless the docs do not say so.

## Done when

- The hub passes `verify.sh` at the baseline (T-14 clears after the first
  nightly backup).
- workload0 and andalusia pass theirs.
- The log is complete, and each line that needed a hand has either a fix in a
  doc or a note why it stays manual.
- #73 to #76 are updated from the log, and RUNBOOK-AUTOMATION.md's "not proven"
  list is shorter.

## Not covered

The se-dev rename. If the installed hub name or base domain changes later, the
hub is rebuilt again under it (SE-DEV-RENAME-PLAN.md, gates 1 and 2).
