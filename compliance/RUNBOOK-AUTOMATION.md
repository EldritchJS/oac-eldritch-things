# What in the runbook could be automatic

*Written 2026-12-15 from a read of [NEW-HUB-RUNBOOK.md](NEW-HUB-RUNBOOK.md),
after Tzu-Mainn suggested automating what is manual. Nothing here is built
yet. The aim is to try the first items on the dev rebuild, once the naming
convention settles (the se-dev rename is parked; see
[SE-DEV-RENAME-PLAN.md](SE-DEV-RENAME-PLAN.md)).*

Each item names its runbook section. "Silent" means the runbook step can be
skipped or done wrong and nothing reports it, which is the best reason to
automate it.

## 1. A value or a flag (checked against oac-apps main, 2026-12-15)

Both of these looked like one-line changes. Neither is, and the reasons
are worth keeping.

**Root LUKS on a pool (6.3): a policy change, not only a value.**
`compliance-hub-policy` has `nodePool.requiredConfig`, a list of ConfigMap
names every NodePool must carry in `spec.config`. Its default is
`[compliance-node-hardening]`, and no hub overrides it (there is no
`values/<hub>/local-cluster/compliance-hub-policy.yaml`). Three things to
settle before adding `98-root-luks-tang`:

- **It is hub-wide, and andalusia would be denied.** andalusia's pool is
  `platform.type: KubeVirt` and has no LUKS entry on purpose (8: the
  FlashBlade encrypts at rest, nothing in the guest). A required entry
  rejects its next NodePool update. The rule needs to apply to Agent-platform
  pools only, which means a template change
  (`object.spec.platform.type == 'Agent'`), not just a value.
- **Existing pools.** `compliant-dev-workload0` has the entry (two pools).
  `se-staging-workload0` has it commented out in main as of the last read of
  this checkout; PR #425 uncommented it, so confirm on upstream main before
  claiming the SE hub is covered.
- **Rolling it out denies updates, not existing pools.** An admission rule
  does not touch what is already running, but any later edit of a pool
  without the entry will be refused. Add the entry to every Agent pool first.

**etcd encryption (4.3): the chart exists, and enabling it as it stands
would change the cipher on live hubs.** `platform-hardening` has
`apiServerEncryption`, off by default; only `se-core` enables it. The dev
hub and `se-prod-hub` have no values for it. Their encryption was set by
hand with the runbook's `oc patch`, and both are live on **`aesgcm`**
(checked 2026-12-15). The chart's default type is **`aescbc`** ("as the hosted
clusters use"). So the step is not redundant, and turning the chart on
without `type: aesgcm` would flip a live hub to another cipher and start a
re-encryption, which 4.3 says to avoid on a busy hub. The fix:

- Set `apiServerEncryption: {enabled: true, type: aesgcm}` in each hub's
  `platform-hardening` values, so git records what the hub already has
  (this is hand state that a reconcile could otherwise undo).
- **Decided 2026-12-15: `aesgcm`, what the hubs already use.** The chart's
  default (`aescbc`) and `se-core`'s live setting then differ from it, so the
  chart default and `values/se-core/platform-hardening.yaml` should change to
  `aesgcm`. On core that starts a re-encryption, which is cheap on a young
  cluster; do it before core carries much. Hosted clusters' secret
  encryption (HyperShift, `aescbc`) is a separate setting and is not covered
  by this decision.
- Then 4.3 becomes "set the value", and the manual `oc patch` goes.

## 2. Move into git, the ISO or a hook

Hand-set state is lost at the next reconcile (see the
hand-cluster-state note), so these belong in the source.

| Runbook | Today | Change |
|---|---|---|
| 4.4 USBGuard | Pause the master pool, apply, unpause, wait; workers again with their own copy | Ship both MachineConfigs in the install manifests, as the `98-*` ones already are. No extra reboot |
| 4.11a ACS taint on 4.22 | Strip four aggregation labels just before the SecuredCluster exists; OLM restores them in about three minutes | A PreSync hook on the `rhacs` app. Temporary (until an OpenShift release carries the OLMConfig field; MOC-issues #937), but every new cluster hits it |
| 4.12 etcd backup volume | Patch the PV to `Retain`, look up the FlashBlade volume name, record it in Secrets Manager | A one-time hook in the etcd-backup chart; the commands are already in its `values.yaml` |
| 4.11, 6.5 ACS registration | Init bundle generated and applied by hand per cluster | MOC-issues #830: a cluster registration secret through the secret store. It works only for a cluster Central has not seen, so the rebuild is the test |

## 3. Scripts

| Runbook | Script | Notes |
|---|---|---|
| 4.1, 4.2, 13.1 | **One node inventory file** that renders `vars.yml`, `portworx.yaml` `nodes:` and `00hosts.yaml` | Two of the three lists in 13.1 fail silently when a node is missing. The generator quotes WWNs. `oac-infra/discovery/discovery-report` already prints the serials and MACs |
| 6.2 approve and label | Take approve-and-label from a `nodes:` list in values, matched on MAC (the Agent's `hostname` is its MAC with dashes) | Removes the product-name selector, which can approve a hub worker (6.2) |
| 13.5 CSRs | Approve only a CSR whose requestor is `node-bootstrapper` and whose CN is a known hostname | Everything else is listed, not approved |
| 6.2, 13.2 wipe | `wipe-node.sh <ip>`, writing its record to `~/oat/wipe-records/` | Must refuse unless the host is running the live ISO, so it cannot touch an installed node. Purge versus Clear is a separate decision (MOC-issues #863) |
| 4.10, 7, 8, 9.1, 13.8 AIDE | A roll helper: health check, pause, wait, unpause, then re-init one node at a time | **Human-triggered, not automatic.** Re-initialising blindly teaches AIDE to accept whatever changed. This is the most repeated manual step in the runbook |
| 6.3, 13.6 node checks | Fold the five per-node checks into `verify.sh` | Default route, `br-storage` port and address, one nameserver, LUKS and Tang, FIPS |
| 11.1 | `resume-app-sync.sh`, the counterpart of `pause-app-sync.sh` | The runbook already notes it is missing; a paused app reports healthy |
| 13.4 | One-time Hard Disk boot override over Redfish, and stale EFI entry cleanup | Redfish call is in 6.2 already |
| 13.7 | Worker retirement: cordon all, move etcd members, drain, power off, then delete the node | Destructive and rare, so last, and with confirmations |
| 1, 2 | **Names and day-one requests:** one `<hub>` variable that prints every identifier that carries the name and drafts the ten day-one PRs and the tracking issue | The rename's real cost is the identifiers in 1. Drafts only; nothing is opened without asking |

## 4. Leave manual, on purpose

- **OIDC key upload (4.5, 6.4).** Whoever can write to the OIDC bucket can
  mint AWS tokens for any cluster. Automating it widens that trust, so it
  needs a security decision first, not a script.
- **Other teams' changes:** DNS, the FlashBlade realm and certificate
  (MOC-issues #643), Keycloak clients, moc-aws roles.
- **Mounting the discovery ISO on the old Lenovo XCCs (6.2).** No
  `InsertMedia` in that firmware; a hardware limit.
- **Removing kubeadmin (11.4).** A decision with an order, not a step.

## 5. Order for the dev rebuild

The rebuild exercises the first-time path (4.x, 6.x) and not day two (13).

1. Adopt etcd encryption into git (`type: aesgcm`, matching the live hubs), then the Agent-only LUKS rule.
2. The node inventory file, then agent approval by MAC.
3. USBGuard in the install manifests.
4. The registration secret (#830), since only a new cluster can test it.
5. The rest as they come up.

Each should be checked on the rebuilt clusters with `verify.sh` and, where
it exists, the harness.
