# Step by step: make the hub compliant, and prove it

> **Scope: compliant builds only.** This is for a compliant hub or cluster:
> FIPS, root disks encrypted over Tang, storage over TLS only, node hardening,
> and the compliance stack with its scans and `verify.sh`. It does not describe a
> standard hub or cluster. Steps that differ for one, such as leaving out the
> compliance marker or encryption, are not covered, and following these steps
> will turn the compliance parts on.

The second half of Part A of BUILD-CHECKLIST.md (`oac-infra/compliance/docs/BUILD-CHECKLIST.md`). It
starts where STEPS-HUB-BUILD.md (`oac-infra/compliance/docs/STEPS-HUB-BUILD.md`) ends: a hub that is
installed, running Argo CD and serving storage over TLS, with the compliance
marker merged and both machine config pools **paused**. It ends with the
hub's baseline scan results and a clean `verify.sh`, which is the gate for
putting any hosted cluster on it. One step is one action in one place. Each
says **Where**, **Do** and **Done when**. The reasons are in
HUB-AND-CLUSTER-RUNBOOK.md (`oac-infra/compliance/docs/HUB-AND-CLUSTER-RUNBOOK.md`) sections 4.10 to 4.14;
section numbers like 4.11a are its.

**This one has not been followed cold.** It was written from the runbook, the
merged scripts and the repos as they are on 2026-12-18. Where a step says "not
checked", that is the part to watch.

## Before step 1

- The checklist's "Set up once" block (`OAT`, `HUB`, `SM`, `CO` and the rest),
  and `export KUBECONFIG=$HUB`.
- Both pools paused. Check:

```
oc get mcp -o custom-columns=NAME:.metadata.name,PAUSED:.spec.paused
```

**Done when:** `master` and `worker` both show `true`. If they show `false`,
the roll in step 3 may already be running: skip to step 3 and watch it, and do
not pause again part way.

## Step 1. Check the compliance apps have synced, and the MachineConfigs are in

**Where:** the hub.

**Do:**

```
oc -n openshift-gitops get applications.argoproj.io | grep -v 'Synced *Healthy'
oc get mc | grep -c '^75-'
```

**Done when:** the second prints about 380, and the first prints only the header
or apps you can explain. Expect some not to be healthy yet: the sibling's
values you copied name the sibling's hosted clusters, so `etcd-backup` and
`audit-logging` may not sync until step 2 is merged, and `rhacs` stays
Degraded or Progressing until step 6. The roll has
not started, because the pools are paused.

## Step 2. Correct the hub's compliance values, while the pools are paused

**Where:** repo `CCI-MOC/oac-apps`, files under `values/<hub>/local-cluster/`.
Step 17 of STEPS-HUB-BUILD.md copied a sibling's files, so some of them name
the sibling. Nothing reboots while the pools are paused, so a correction is
cheap now.

**Do:** read each file and change what belongs to this hub. What each one
holds that is the hub's (from `se-prod-hub`'s files on 2026-12-18):

| File | Hub-specific content |
|---|---|
| `compliance-operator.yaml` | the tailored profiles' `spec.title`, `description` and rationale strings name the sibling or the hub (`CIS (<hub>)`): search for the sibling's name; the `vendorRegex` lists namespaces that must exist on this hub; `scanSetting.rawResultStorage.storageClassName: pure-fb-nfsv4` |
| `compliance-node-hardening.yaml` | `nodePool.enabled` and `nodePool.fioStaticPodResourcesDir`: copy the sibling's. The sibling's comment calls the second "test only" and not supported by Red Hat, and `se-prod-hub` also sets it true, so it is a judgement call to confirm for a production hub |
| `audit-logging.yaml` | the Loki `storageClassName` and its retention; `forwarder.hostedControlPlanes`; and three that name the sibling: `logAlerts.ruleNamespaces` (`clusters-...`), `logAlerts.cluster` (the sibling's own name: set it to the hub) and `auditWriters.clusters` (one ServiceAccount, token and ClusterRoleBinding per cluster listed). **Empty the two lists**; they get entries as hosted clusters arrive |
| `etcd-backup.yaml` | `hostedClusters:` **must be emptied**: a copy from compliant-dev-infra names `compliant-dev-workload0` and `andalusia`, and for each entry the chart creates a Role, CronJob and PVC in the namespace `clusters-<name>`, which does not exist on a new hub, so the app will not sync. The `image` digest; `storage.storageClassName: ""` means the default class, which must be the FlashBlade one for step 7 |
| `file-integrity.yaml` | `extraExcludes`: the LVM paths a hub with LVM Storage workers needs |
| `rhacs.yaml` | `securedCluster.clusterName: <hub>`, which must equal the name you give Central in step 6 |
| `namespace-guardrails-app.yaml` | one block per namespace, its quota and which network flows it allows. Copy the sibling's and add a block for any namespace on this hub it lacks |

`compliance-results-archive.yaml` exists for compliant-dev-infra and not for
`se-prod-hub`; leave it out unless you want the archive. If a hub-specific
value is wrong, the compliance apps will deploy it. The
compliance-operator tailoring in particular decides which rules count as
failures in step 8.

**Done when:** each file is correct for this hub and the PR is merged. The
oac-apps commit rules are in STEPS-HUB-WORKER.md (`oac-infra/compliance/docs/STEPS-HUB-WORKER.md`) step 6.

## Step 3. Agree a time, check the hub's health, and unpause the pools

**Where:** the hub. **This reboots every node, one node at a time in each
pool, about 10 minutes each**, so the hub is busy for an hour or more. Tell the
other people on the hub first.

**Do:** run the health check:

```
oc get nodes                                              # all Ready
oc get co | grep -v 'True *False *False'                  # only the header
oc -n openshift-gitops get applications.argoproj.io | grep -v 'Synced *Healthy'
```

Then unpause both pools (each rolls its own nodes one at a time) and wait:

```
oc patch mcp master --type merge -p '{"spec":{"paused":false}}'
oc patch mcp worker --type merge -p '{"spec":{"paused":false}}'
oc get mcp -w        # wait for UPDATING True first, then for UPDATED True on both
oc wait mcp/master --for=condition=Updated --timeout=180m
oc wait mcp/worker --for=condition=Updated --timeout=180m
```

Run the `oc wait` lines only once `oc get mcp` shows `UPDATING True`: straight
after unpausing, a pool can still say `Updated` for a moment and the wait
returns at once.

To stop between nodes, pause the pool again. A kubelet that stops reporting
for more than 10 minutes while its node still answers can be restarted:
`oc debug node/<node> -- chroot /host systemctl restart kubelet`.

**Done when:** both pools are `Updated` and `Degraded False`, every node is
`Ready`, and `oc get co` is clean. If a node does not come back, the
runbook's section 9 (disk unlock rows) covers the commonest cause: no route
to Tang.

## Step 4. Re-initialise AIDE

**Where:** the hub. After any MachineConfig roll AIDE flags the
machine-config daemon's own files (`/etc/machine-config-daemon/previous-logs/`)
on every node that rebooted. Re-initialising makes whatever is on the node the
new baseline, so **read what changed first**.

**Do:** wait about 15 minutes after the last node is back. AIDE's `Failed`
result only appears on its next scan, so an earlier plan may say nothing needs
doing. The script needs `oc` and `jq`. First the plan, which changes nothing:

```
$OAT/oac-apps/compliance/tools/aide-reinit.sh
```

It lists every node whose last result is not `Succeeded` and the paths each
`Failed` result names, and marks any path the runbook's AIDE row (section 9.1)
does not call expected. Read the `UNEXPECTED` ones.
Then, if all is as expected:

```
$OAT/oac-apps/compliance/tools/aide-reinit.sh --apply
```

One node at a time, each waiting about 15 minutes for the next scan. It
refuses while a pool is updating. If it stops at an unexpected path, look at
the path and only then pass `--accept-unexpected`.

**Done when:**

```
oc get fileintegritynodestatuses -n openshift-file-integrity
```

shows `Succeeded` on every node.

## Step 5. Check the ACS entitlements, and wait for Central

**Where:** the hub. The pull secret has to reach the add-on images, not only
OpenShift's. A pull secret from an account without the ACM and ACS
entitlements installs fine and fails later, one image at a time, as "denied:
Token rejected by upstream registry".

**Do:**

```
oc debug node/<a worker> -- chroot /host bash -c '
  for i in rhacm2/thanos-rhel9:v2.17 advanced-cluster-security/rhacs-central-db-rhel9:5.0.0; do
    podman pull -q --authfile /var/lib/kubelet/config.json registry.redhat.io/$i >/dev/null && echo "ok   $i" || echo "FAIL $i"
  done'
oc -n stackrox rollout status deploy/central --timeout=30m
```

**Done when:** both images print `ok`, and Central's rollout completes. Any
`FAIL`: the account behind `hub-images/pull-secret` needs those subscriptions;
use a pull secret from one that has them. The image tags are those on the
runbook's date, so check the versions against the hub's.

## Step 6. Register the hub with ACS

**Where:** the hub, in your oac-apps checkout. The script is `setup-acs.sh`
(oac-apps #454). **It has not been run on a real cluster.** It:

1. strips the OLM role-aggregation labels from the four ACS ClusterRoles, so
   the operator does not mark the new SecuredCluster as tainted (RHSB-2026-022,
   runbook 4.11a), and **stops** if the ACS operator is not installed yet;
2. deletes a SecuredCluster that is already tainted, so Argo CD recreates it;
3. generates an init bundle on Central and applies it to the target cluster,
   skipping if the bundle's secrets already exist;
4. waits up to 5 minutes for the SecuredCluster to be `Available`.

**Do:** for a hub, point both kubeconfigs at the hub. Your oac-apps checkout
must be on current `main`: `bootstrap/setup-acs.sh` is not on older branches.

```
cd $OAT/oac-apps
git checkout main && git pull
HUB_KUBECONFIG=$HUB KUBECONFIG=$HUB CLUSTER_NAME=<hub> bootstrap/setup-acs.sh
```

`CLUSTER_NAME` must equal `securedCluster.clusterName` in `rhacs.yaml` (step 2).
The init bundle is a credential: the script handles it, and you should never
copy it into a repo or a ticket.

**Done when:** it prints `SecuredCluster is Available.` and `=== Done ===`. If
it says the SecuredCluster is tainted again (OLM puts the labels back within
about three minutes), run the same command again: it is safe to repeat. If it
says "not Available after 5 minutes", nudge the operator (the command is in
the script's message) and look at
`oc -n stackrox get securedcluster -o yaml`.

## Step 7. Record the etcd backup volume outside the hub

**Where:** the hub and Secrets Manager. By hand, on purpose: the backup has to
be findable without the hub. Repeat if the claim is ever recreated, because the
volume's name changes with it.

**Do:** the commands are in `charts/etcd-backup/values.yaml` in oac-apps (the
comment block above `retain`). In outline:

```
PV=$(oc get pvc etcd-backup -n etcd-backup -o jsonpath='{.spec.volumeName}')
oc patch pv "$PV" -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
VH=$(oc get pv "$PV" -o jsonpath='{.spec.csi.volumeHandle}')
oc get purevolume "$VH" -n portworx -o jsonpath='{.spec.volumeName}'
```

Store that volume name in Secrets Manager as `cluster/<hub>/etcd-backup-volume`.
The compliance evidence volumes should be `Retain` too.

**Done when:** the PV's reclaim policy reads `Retain`, and
`aws --profile $SM secretsmanager describe-secret --secret-id cluster/<hub>/etcd-backup-volume`
finds the secret. **Not checked:** the exact command to store the value; copy how
a sibling's secret was made.

## Step 8. Scan, then verify, then keep the first results

**Where:** the hub. Scans run nightly at 01:00; this runs them now.

**Do:**

```
for s in $(oc -n openshift-compliance get compliancescans -o name); do
  oc -n openshift-compliance annotate $s compliance.openshift.io/rescan= --overwrite
done
oc -n openshift-compliance get compliancescans            # wait: all DONE, about 15 minutes
oc -n openshift-compliance get compliancecheckresults -l compliance.openshift.io/check-status=FAIL
cd $OAT/oac-apps/compliance/tests && ./verify.sh
```

`verify.sh` changes no configuration (it creates short-lived debug pods and a
test pod, and `--save-baseline` writes a file). It checks FIPS, TLS, the scans, ACS, the registry
allowlist, SCCs, etcd backups, file integrity, LUKS and Tang on every disk,
token timeouts, chrony, the audit profile, USBGuard, default-deny network
policies and the admission policies. It also checks that the monitoring those
rely on works (alert destinations, rejected ServiceMonitors, rules loaded by a
ruler), because each of those fails without saying so.

**Two failures to expect on a new hub.** T-14 (etcd backup) fails with "no
successful backup job on record" until a first backup has run: the CronJob runs at
02:30 UTC, or create a job from it now (`oc -n etcd-backup get cronjob`) and wait
for it. It also fails if the volume is not `Retain`, which is step 7. T-25
(default-deny network policies) reads
`tests/networkpolicy-default-deny-accepted.txt`, keyed by namespace.

**Done when:** every FAIL is fixed or is on the hub's known list. The three
scan rules compliant-dev-infra does not pass, all known on 2026-11-24 (the
network-policy gap has been partly closed since 2026-11-30; see runbook 4.14):

| Rule | Why |
|---|---|
| `kubeadmin-removed` (also CIS) | a known gap: the kubeadmin login is a shared account, so the audit log cannot tell who used it |
| `configure-network-policies-namespaces` (also CIS) | not yet closed everywhere: to be decided for production |
| `cluster-wide-proxy-set` | a recorded plan-of-action item; nothing planned |

Any other FAIL is new: stop and find out why, then fix it in git. Then save the
first results as the hub's baseline:

```
./verify.sh --save-baseline
```

It runs every test and records the FAIL counts in `baseline-<cluster>.txt` in
the current directory (so run it from `compliance/tests`, as above), with
`<cluster>` taken from the API server's host name, which may not be exactly
`<hub>`. Use `-l` to list the tests and `-t t14,t25` to run some. Commit that file next to `verify.sh`; it is the record the next scan is
compared with.

Optionally, also check the admission policies by dry run (BUILD.md Part 1,
step 7): a cleartext FlashBlade StorageClass and four non-compliant
HostedClusters and NodePools must each be denied, and the compliant ones
accepted. These create nothing.

## What you have now

A hub that is installed, hardened, encrypted, scanned, and registered with ACS,
with its first results recorded. Hosted clusters can go on it (the runbook's
section 5 lists what the hub needs first). Part B of the checklist is next.

## Parts of this still by hand, and why

- **Step 2** is judgement: which namespaces and values belong to this hub.
- **Step 3's pause and unpause** is a decision about when the hub can take an
  hour of reboots.
- **Step 7** is by hand on purpose, so the backup can be found without the hub.
- **Step 8's baseline commit** goes next to `verify.sh` (`compliance/tests/`); where baselines
  should live long term is open (BUILD-REQUIREMENTS.md part 4).
