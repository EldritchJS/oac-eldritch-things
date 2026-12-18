# What in the runbook could be automatic

*Written 2026-12-15 from a read of [HUB-AND-CLUSTER-RUNBOOK.md](HUB-AND-CLUSTER-RUNBOOK.md),
after a suggestion to automate what is manual, and **audited the same
day against oac-apps main (e5e39de) and oac-infra main**. The first version
was written from the runbook alone and was wrong about four items. Nothing
here has been run by me; "exists" means the file is in the repo.*

The build procedure that uses these tools is [BUILD-WITH-AUTOMATION.md](BUILD-WITH-AUTOMATION.md).

The aim is to try the first items on the dev rebuild, once the naming
convention settles (the se-dev rename is parked; see
SE-DEV-RENAME-PLAN.md).

## 0. What already exists, and the runbook does not say

| What | Where | Covers | Runbook |
|---|---|---|---|
| `bootstrap/setup-compliance-hub.sh` (oac-apps #412, 2026-12-12) | oac-apps | FIPS check on every node, LUKS and Tang check, the etcd `aesgcm` patch and wait for `Encrypted`, USBGuard on masters then workers | 4.3 and 4.4 give the same steps as hand commands and never name it |
| `bootstrap/machineconfigs/usbguard-enable*.yaml` | oac-apps | The two USBGuard MachineConfigs. **Byte-identical** to the copies `hub-images` puts in the install manifests (oac-infra #66) | The runbook (4.4) now points at these and at the install manifests; two copies can drift, so keep them identical |
| `infra/update-agents.yaml` | oac-infra | Finds an Agent by the node's MAC (OpenStack, or `mac_addr` in `00hosts.yaml` for BMC hosts), sets its hostname, labels it with cluster and resource class, approves it | 6.2 does all of this by hand, picking by product name. I have not run the playbook, so whether it suits the workload0 workers is untested |
| `nodePool.usbguardEnable` in `compliance-node-hardening` | oac-apps | USBGuard on hosted-cluster workers, by a oneshot unit | Not mentioned. Only the hub needs the MachineConfigs |
| `hub-images/.../lvms-disk.sh.j2` and `group_vars/<hub>/vars.yml` | oac-infra | Renders the LVM disk MachineConfig from the worker list | Runbook 13.1 (accurate) |
| `scripts/kubectl-agents`, `scripts/agent-addresses.sh` | oac-apps | List Agents (approved, cluster, BMC, addresses). Read-only | Not mentioned; useful for 6.2's "read the list first" |

Confirmed **not** to exist: a resume counterpart to `pause-app-sync.sh`
(only `add ... deny`, 24h, every minute); any wipe-with-record script
(oac-infra has none; the records in `~/oat/wipe-records` were made by hand);
a CSR approver; a re-init helper for AIDE (the file-integrity chart README
only shows the annotate command); per-node checks in `verify.sh` (no
default-route, `br-storage` or nameserver check); a hook for the ACS label
workaround or for `Retain` on the etcd-backup PV (the chart README has the
commands only); a generator for the day-one PRs.

## 1. A value or a flag (checked against oac-apps main)

**Root LUKS on a pool (6.3): a policy change, not only a value.**
`compliance-hub-policy` has `nodePool.requiredConfig`, a list of ConfigMap
names every NodePool must carry in `spec.config`. Its default is
`[compliance-node-hardening]`, and no hub overrides it. Before adding
`98-root-luks-tang`:

- **It is hub-wide, and andalusia would be denied.** andalusia's pool is
  `platform.type: KubeVirt` and has no LUKS entry on purpose (8: the
  FlashBlade encrypts at rest, nothing in the guest). The rule needs to apply
  to Agent-platform pools only, which is a template change
  (`object.spec.platform.type == 'Agent'`), not just a value.
- **Existing pools.** `compliant-dev-workload0` has the entry (two pools).
  `se-staging-workload0` got it in PR #425 (merged 2026-12-14).
- **Admission does not touch what is running.** Any later edit of a pool
  without the entry is refused, so add the entry to every Agent pool first.

**etcd encryption (4.3): done, in git (oac-apps #426, merged 2026-12-16).**
`aesgcm` is the chart default and both hubs set it in their values; the etcd
patch is out of the script. `se-core` stayed on `aescbc`, pinned in its values
(moving it is deferred), so nothing re-encrypted. Checked on all three hubs
after the merge. Hosted clusters' secret encryption
(`HostedCluster.spec.secretEncryption`, `aescbc`) is separate and not covered.

## 2. Move into git, the ISO or a hook

Hand-set state is lost at the next reconcile, so these belong in the source.

| Runbook | Repo | Today | Change |
|---|---|---|---|
| 4.4 USBGuard on the hub | oac-infra (`hub-images` builds the install manifests); the MachineConfigs are now in oac-apps `bootstrap/` | The script (or hand commands) pauses the pool, applies, unpauses and waits; masters, then workers | If the script becomes a verifier, ship both MachineConfigs in the install manifests, as the `98-*` ones already are: no extra hub reboot. One copy only (see section 0) |
| 4.11a ACS taint on 4.22 | oac-apps | Strip four aggregation labels just before the SecuredCluster exists; OLM restores them in about three minutes | A PreSync hook on the `rhacs` app. Temporary (until an OpenShift release carries the OLMConfig field; MOC-issues #937), but every new cluster hits it |
| 4.12 etcd backup volume | oac-apps | Patch the PV to `Retain`, look up the FlashBlade volume name, record it in Secrets Manager | A one-time hook in the etcd-backup chart; the commands are in its `values.yaml` |
| 4.11, 6.5 ACS registration | oac-apps | Init bundle generated and applied by hand per cluster | MOC-issues #830: a cluster registration secret through the secret store. It works only for a cluster Central has not seen, so the rebuild is the test |

## 3. Scripts

The split: anything that touches a node before it joins a cluster (wipe,
boot, inventory, approving Agents) belongs in oac-infra, which already has
the power and boot playbooks, `update-agents.yaml`, the inventory and the
discovery ISO. Anything that runs inside a cluster belongs in oac-apps.

| Runbook | Repo | Script | Notes |
|---|---|---|---|
| 6.2 approve and label | oac-infra | Use the existing `infra/update-agents.yaml`, and say so in the runbook | Matches on MAC, so it does not have the product-name hazard. First check it works for the workload0 workers (it was written for the ESI path) |
| 4.1, 4.2, 13.1 | oac-infra (renders `vars.yml` and `00hosts.yaml`); oac-apps for `portworx.yaml` | **One node inventory file** that renders `vars.yml`, `portworx.yaml` `nodes:` and `00hosts.yaml` | Two of the three lists in 13.1 fail silently when a node is missing. The generator quotes WWNs. `oac-infra/discovery/discovery-report` already prints the serials and MACs |
| 13.5 CSRs | oac-infra | Approve only a CSR whose requestor is `node-bootstrapper` and whose CN is a known hostname | Everything else is listed, not approved |
| 6.2, 13.2 wipe | oac-infra | `wipe-node.sh <ip>`, writing its record to `~/oat/wipe-records/` | Must refuse unless the host is running the live ISO. It could live in the discovery ISO (`discovery-init`) or as a playbook beside `power-control.yaml`. **Open: where the record is kept.** Today the records are files in `~/oat/wipe-records`, outside any repo, and 800-171 3.8.3 wants them kept. Purge versus Clear is a separate decision (MOC-issues #863) |
| 4.10, 7, 8, 9.1, 13.8 AIDE | here (`tools/` or `compliance/`): needs `oc` and a person | A roll helper: health check, pause, wait, unpause, then re-init one node at a time | **Human-triggered, not automatic.** Re-initialising blindly teaches AIDE to accept whatever changed. The most repeated manual step in the runbook |
| 6.3, 13.6 node checks | here, in `verify.sh` | Fold the five per-node checks into `verify.sh` | Default route, `br-storage` port and address, one nameserver, LUKS and Tang, FIPS. FIPS and LUKS+Tang overlap with the script's verify half; one of them should own it |
| 11.1 | oac-apps, next to `pause-app-sync.sh` | `resume-app-sync.sh`, the counterpart of `pause-app-sync.sh` | The runbook already notes it is missing; a paused app reports healthy |
| 13.4 | oac-infra | One-time Hard Disk boot override over Redfish, and stale EFI entry cleanup | Redfish call is in 6.2 already. oac-infra's `boot-image.yaml` uses `racadm` and OpenStack, not this |
| 13.7 | oac-infra (node and BMC work), though it also moves etcd members | Worker retirement: cordon all, move etcd members, drain, power off, then delete the node | Destructive and rare, so last, and with confirmations |
| 1, 2 | here: it spans repos | **Names and day-one requests:** one `<hub>` variable that prints every identifier that carries the name and drafts the ten day-one PRs and the tracking issue | The rename's real cost is the identifiers in section 1 of the runbook. Drafts only; nothing is opened without asking |

## 4. Leave manual, on purpose

- **OIDC key upload (4.5, 6.4).** Whoever can write to the OIDC bucket can
  mint AWS tokens for any cluster. Automating it widens that trust, so it
  needs a security decision first, not a script.
- **Other teams' changes:** DNS, the FlashBlade realm and certificate
  (MOC-issues #643), Keycloak clients, moc-aws roles.
- **Mounting the discovery ISO on the old Lenovo XCCs (6.2).** No
  `InsertMedia` in that firmware; a hardware limit.
- **Removing kubeadmin (11.4).** A decision with an order, not a step.
- **The ACS role-aggregation workaround (4.11a).** Decided 2026-12-16 to keep it
  manual. It strips four aggregation labels off the operator's ClusterRoles
  just before a SecuredCluster is created, and OLM puts them back in about
  three minutes. A PreSync hook would need a ServiceAccount that can patch
  ClusterRoles, which is the boundary the taint check exists to protect, and the
  workaround is temporary: it goes when an OpenShift release carries the
  OLMConfig field (MOC-issues #937). It stays a checklist item in 4.11a.
- **`Retain` on the etcd-backup volume (4.12).** Decided 2026-12-16 to keep it
  manual. A hook would save one command per hub, and it would need a
  ServiceAccount that can patch any PersistentVolume in the cluster; its second
  half, recording the FlashBlade volume name, needs write access to Secrets
  Manager. A standing privilege for a one-time step is the wrong trade. The
  commands stay in the etcd-backup chart's `values.yaml`, and 4.12 stays a
  checklist item.

## 5. Order for the dev rebuild

The rebuild exercises the first-time path (4.x, 6.x) and not day two (13).

1. Let #426 land and the script become a verifier; put USBGuard in the
   install manifests (one copy of the MachineConfigs).
2. The Agent-only LUKS rule.
3. Try `update-agents.yaml` for the workers, and write it into 6.2.
4. The node inventory file.
5. The registration secret (#830), since only a new cluster can test it.
6. The rest as they come up.

Each should be checked on the rebuilt clusters with `verify.sh` and, where
it exists, the harness.

## 6. Status, 2026-12-18

Three groups: **done**, **built and merged but not proven on the real
thing**, and **not built or kept manual**. Nothing is waiting in review.
PR numbers are in oac-apps, oac-infra or `oac-infra/scripts/` as stated.

### Done: merged, and run on real clusters or hardware

| Item | What it does | Evidence |
|---|---|---|
| Agent-only LUKS rule (section 1) | Encrypts only the agent's ConfigMap, matched by name suffix. oac-apps [#442](https://github.com/CCI-MOC/oac-apps/pull/442) | Tried on compliant-dev-infra with a warn-only policy and dry runs |
| Compliance verifier (sections 0, 2) | `bootstrap/verify-compliance-hub.sh`, oac-apps [#444](https://github.com/CCI-MOC/oac-apps/pull/444). Overlaps `setup-compliance-hub.sh`; tidy later | Passes on compliant-dev-infra and se-prod-hub, fails on andalusia as it should |
| `resume-app-sync.sh` (section 3) | Pauses and resumes an Argo app's sync. oac-apps [#443](https://github.com/CCI-MOC/oac-apps/pull/443) | Real app: pause blocked a sync, resume let it through |
| AIDE re-init | `oac-apps/compliance/tools/aide-reinit.sh` | `--apply` on real nodes 2026-12-17, incl. all four compliant-dev-workload0 nodes. Each node's next scan takes 6 to 30 minutes |
| CSR approver | `scripts/approve-node-csrs.sh`: approves only CSRs for named nodes, from the right signer and requestor | Real 2026-12-18 on <spare-node-1> (client and serving CSRs), then two workers whose address changed. Hostile CSRs refused against a fake `oc` |
| BMC control | `scripts/bmc-node.sh`: status, inventory, boot-iso, eject-media, one-time disk boot, boot-clear, power-off, force-off; checks the node's serial first | Real XCCs (<spare-node-1>, N04) 2026-12-17/18 |
| Wipe with a record | oac-infra [#68](https://github.com/CCI-MOC/oac-infra/pull/68): NIST 800-88 Clear, read-back, one `RECORD` line per disk | Run on <spare-node-3> and <spare-node-1>. The record is copied off the console by hand (see "Not built") |
| Worker retirement | `scripts/retire-workers.sh`: cordon, move-etcd, drain, delete-node | `--apply` run 2026-12-18 retiring <spare-node-1>. A real etcd member move is still untried: N02 had none |
| Node-list check | `scripts/check-node-lists.py`: vars.yml, portworx.yaml and 00hosts.yaml name the same nodes; WWNs quoted | Passes on compliant-dev-infra and se-prod-hub |

### Built and merged, not proven on the real thing

| Item | What is missing |
|---|---|
| USBGuard in the install manifests (section 2), oac-infra [#66](https://github.com/CCI-MOC/oac-infra/pull/66) | A test media build puts both MachineConfigs in the installer's state. Not shown: that USBGuard ends up enabled on a freshly installed hub. Only the rebuild shows it |
| `update-agents.yaml` for workers (section 3), oac-infra [#67](https://github.com/CCI-MOC/oac-infra/pull/67) | `--check` against compliant-dev-infra matched all four workload0 hosts. Never run for real |
| `bootstrap/setup-acs.sh`, oac-apps [#454](https://github.com/CCI-MOC/oac-apps/pull/454), merged 2026-12-18 | A script for runbook 4.11a (the ACS taint) and the init bundle. It now stops if the operator is not installed yet, and says to re-run if the new SecuredCluster is tainted again (two review points). **It has not been run**, and a cluster registration secret is still untested (#830) |
| `hub-images/render-lvms-disk-mc.py`, oac-infra [#71](https://github.com/CCI-MOC/oac-infra/pull/71), merged 2026-12-18 | Renders `98-worker-lvms-disk` from vars.yml, diffs it against the live MachineConfig and applies it (rolls the worker pool). The plan was run on both hubs, and showed the real difference after <spare-node-1> left. **`--apply` has not been run** |

### Not built, or kept manual on purpose

| Item | Why |
|---|---|
| Where the wipe record is kept | **Not decided.** The script prints it; today it is copied off the console by hand |
| ACS registration secret (#830) | **Not built.** Can only be tested on the rebuild |
| etcd-backup `Retain` hook | **Manual, on purpose** (section 4): a standing PersistentVolume-patching privilege and Secrets Manager write access, for one command per hub |
| ACS PreSync hook | **Manual, on purpose** (section 4): a hook would have to patch ClusterRoles, and the workaround is temporary (MOC-issues #937) |

Needed for the rebuild and not automation: the FIPS build host takes the shared
`builder` account for test builds (`NO_STORE=1 NO_UPLOAD=1`), your own login for
real ones (runbook 4.2).
