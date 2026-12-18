# Build checklist: compliant hubs and clusters

> **Scope: compliant builds only.** This is for a compliant hub or cluster:
> FIPS, root disks encrypted over Tang, storage over TLS only, node hardening,
> and the compliance stack with its scans and `verify.sh`. It does not describe a
> standard hub or cluster. Steps that differ for one, such as leaving out the
> compliance marker or encryption, are not covered, and following these steps
> will turn the compliance parts on.

The same builds as [BUILD-WITH-AUTOMATION.md](BUILD-WITH-AUTOMATION.md), as a
list you work down: tick a box, run the command, check the **Expect** line.
The reasons, the failure modes and the exact values are in
[HUB-AND-CLUSTER-RUNBOOK.md](HUB-AND-CLUSTER-RUNBOOK.md); section numbers like
4.3 are its. A step marked **by hand** has no tool, and the runbook says how.

Do one part at a time: **A** a hub, **B** a hosted workload cluster on it,
**C** a worker added to a hub, **D** a hosted cluster whose workers are VMs on
a hypervisor cluster. Stop at the first Expect that does not hold and
read the runbook's section 9.

## Set up once

- [ ] Variables (use your own paths and profiles). `OAT` is the directory
  that holds your checkouts of oac-apps and oac-infra, side by side
  (`$OAT/oac-apps`, `$OAT/oac-infra`). The scripts and tests are in `oac-infra`,
  under `compliance/`. Anywhere will do:

```
export OAT=<base directory>               # eg /tmp/build, or wherever the three repos are
export BUILD_HOST=<fips build host>       # address of the FIPS build host; ISOs are built there
export BOOT_URL=http://<boot server>/boot # where the BMCs pull ISOs from; reachable only from the build host
export BMCPW=<bmc pw file>                # BMC passwords, one "label: password" per line; never printed or committed
export KUBE_PATH=<kubeconfig dir>         # a private directory (chmod 700) for kubeconfigs, outside every repo
export HUB=$KUBE_PATH/kubeadmin-<hub>     # the hub's kubeconfig, kept out of every repo
export SM=<secrets manager aws profile>   # AWS_PROFILE for Secrets Manager
export CO=<cluster operator aws profile>
bmc() { $OAT/oac-infra/compliance/tools/bmc-node.sh --bmc "$BMC" --serial "$SERIAL" \
          --pass-file "$BMCPW" --pass-line "$LINE" "$@"; }   # set BMC, SERIAL, LINE per node
```

- [ ] Check the checkouts are there:

```
for r in oac-apps oac-infra; do [ -d "$OAT/$r/.git" ] && echo "ok   $r" || echo "MISSING $OAT/$r"; done
```

---

## A. A hub

The long form of this part, up to a working hub, is [STEPS-HUB-BUILD.md](STEPS-HUB-BUILD.md) (steps A1 to A13 here). The rest of the hub (node hardening, AIDE, ACS, the etcd backup record, the scans) is STEPS-HUB-COMPLIANCE.md (`oac-apps/compliance/docs/STEPS-HUB-COMPLIANCE.md`) (A14 to A18).

### Before the hardware

- [ ] **A1. Day-one requests** (DNS, AWS roles, Keycloak, FlashBlade realm). **By hand**, in parallel, runbook 2 and 3.
- [ ] **A2. Install vars** in oac-infra `hub-images/group_vars/<hub>/vars.yml` and the `00hosts.yaml` entries, one PR. **By hand**, 4.1 and 4.2. Quote every WWN.
- [ ] **A3. The node lists agree.**

```
$OAT/oac-infra/compliance/tools/check-node-lists.py <hub> --infra $OAT/oac-infra --apps $OAT/oac-apps
```
Expect: no disagreement, exit 0.

### Wipe, boot media, install

- [ ] **A4. Wipe every reused node**, with a record. Turn any hardware RAID off first (6.2, RAID section). Per node:

```
BMC=<bmc ip> SERIAL=<serial> LINE=<n>
bmc --url $BOOT_URL/<wipe iso> boot-iso      # the published wipe ISO
```
At the console press Enter at the GRUB menu, then Enter at "Press Enter to wipe N disk(s)". Expect: a `RECORD ... result=PASS` line per disk and `WIPE COMPLETE`. **Copy those lines.** Then `bmc eject-media`.

- [ ] **A5. Build the boot media** on the FIPS build host:

```
ssh -A <you>@$BUILD_HOST
cd hub-images
aws sso login --use-device-code --profile <profile>
AWS_PROFILE=<profile> ./build.sh <hub>
```
Expect: `ISO generated successfully`, then the rsync line. It also stores the new kubeadmin kubeconfig in Secrets Manager.

**Careful on an existing hub.** A real run replaces `cluster/<hub>/kubeadmin` in Secrets Manager with the new, not-yet-installed cluster's kubeconfig, and replaces the ISO on the boot server. To try the build without either, run it with `NO_STORE=1 NO_UPLOAD=1` in front (`hub-images/README.md`). Use `NO_UPLOAD=1` and move the ISO yourself if you have no agent to forward.

- [ ] **A6. Boot the six nodes** from `$BOOT_URL/<hub>-agent.x86_64.iso`. **By hand**, 4.3.

- [ ] **A7. Wait for the install.**

```
openshift-install agent wait-for install-complete --dir output/<hub>/work
```
Expect: `Install complete!` in about an hour.

- [ ] **A8. Fetch the kubeconfig:**

```
(umask 077; aws --profile $SM secretsmanager get-secret-value --secret-id cluster/<hub>/kubeadmin \
  --query SecretBinary --output text | base64 -d > $HUB)
```

- [ ] **A9. First checks** (FIPS, and LUKS bound to Tang on every disk):

```
cd $OAT/oac-apps && KUBECONFIG=$HUB bootstrap/verify-compliance-hub.sh
```
Expect: exit 0. Any failure: reinstall.

### Identity, Argo, storage

- [ ] **A10. Service account issuer and OIDC keys:**

```
aws sso login --profile $CO
KUBECONFIG=$HUB AWS_PROFILE=$CO CLUSTER_NAME=<hub> bootstrap/setup-oidc.sh -f
```
Answer yes when it asks to set the issuer. Expect: `kube-apiserver` Available, not Progressing (about 20 minutes). Then merge the moc-aws PR from 3.

- [ ] **A11. The hub's values**, one oac-apps PR: `values/<hub>/local-cluster/*.yaml` and `hosted-clusters/<hub>/compliance.yaml`, the marker. **By hand**, 4.6 and 4.10; copy compliant-dev-infra's. Expect: the PR's checks pass.

- [ ] **A12. Bootstrap Argo:**

```
cd $OAT/oac-apps
KUBECONFIG=$HUB bootstrap/setup-gitops.sh
helm template bootstrap ./bootstrap --set hubName=<hub> | KUBECONFIG=$HUB oc apply -f -
KUBECONFIG=$HUB oc -n openshift-gitops get applications.argoproj.io
```
Expect: all Synced and Healthy after about 30 minutes. `hub-portworx` stays Degraded until A13 passes; re-sync it by hand then.

- [ ] **A13. Storage is TLS only, before any volume:**

```
cd $OAT/oac-infra/compliance
KUBECONFIG=$HUB AWS_PROFILE=$SM tests/hub-preflight.sh <hub>
KUBECONFIG=$HUB oc get sc
KUBECONFIG=$HUB oc -n nfs-tls get pods
```
Expect: every check PASS; `pure-fb-nfsv4` is the default class; `tlshd` Running on every node.

### Compliance

- [ ] **A14. Node hardening reboots every node** (about 380 MachineConfigs, 10 minutes a node). Agree a time, then:

```
export KUBECONFIG=$HUB
oc patch mcp master --type merge -p '{"spec":{"paused":true}}'
oc patch mcp worker --type merge -p '{"spec":{"paused":true}}'
# merge the compliance PR, then:
oc get mc | grep -c '^75-'                    # about 380
oc patch mcp master --type merge -p '{"spec":{"paused":false}}'
oc patch mcp worker --type merge -p '{"spec":{"paused":false}}'
oc wait mcp/master --for=condition=Updated --timeout=180m
```

- [ ] **A15. Re-initialise AIDE**, one node at a time, after you have looked at what changed:

```
KUBECONFIG=$HUB $OAT/oac-apps/compliance/tools/aide-reinit.sh          # plan
KUBECONFIG=$HUB $OAT/oac-apps/compliance/tools/aide-reinit.sh --apply
```
Expect: `Succeeded` on every node in `fileintegritynodestatuses`.

- [ ] **A16. ACS: init bundle and the taint workaround** (4.11, 4.11a), once Central is up and the `rhacs` operator is installed:

```
cd $OAT/oac-apps
HUB_KUBECONFIG=$HUB KUBECONFIG=$HUB CLUSTER_NAME=<hub> bootstrap/setup-acs.sh
```
Expect: `SecuredCluster is Available`. If it says the SecuredCluster was tainted again, run it again.

- [ ] **A17. Record the etcd backup volume outside the hub.** **By hand**, on purpose, 4.12: `Retain` on the PV, the FlashBlade volume name into Secrets Manager as `cluster/<hub>/etcd-backup-volume`.

- [ ] **A18. Scan, verify, archive the baseline:**

```
export KUBECONFIG=$HUB
for s in $(oc -n openshift-compliance get compliancescans -o name); do
  oc -n openshift-compliance annotate $s compliance.openshift.io/rescan= --overwrite; done
oc -n openshift-compliance get compliancescans        # all DONE, about 15 minutes
cd $OAT/oac-apps/compliance/tests && ./verify.sh
```
Expect: every FAIL fixed or in the known list (4.14). Save the first results as `tests/baseline-<hub>.txt`.

---

## B. A hosted workload cluster

The long form of this part, one action per step, is STEPS-HOSTED-CLUSTER.md (`oac-apps/compliance/docs/STEPS-HOSTED-CLUSTER.md`).

Only after the hub passes A18.

- [ ] **B1. Requests:** Keycloak client, FlashBlade realm, DNS. **By hand**, 6.1, in parallel.
- [ ] **B2. The cluster's values** in `hosted-clusters/<hub>/<cluster>/`. **By hand**, 6.1. **Hold the `hosted-clusters` entry back** until the workers are ready.
- [ ] **B3. Get the hub's discovery ISO** and put it on the boot server under a new name:

```
KUBECONFIG=$HUB oc get infraenv -n hardware-inventory hardware-inventory -o jsonpath='{.status.isoDownloadURL}{"\n"}'
```
Download it (it carries a token: do not paste it anywhere), copy it to `/srv/boot` on the boot server through the build host.

- [ ] **B4. Wipe each worker** as A4, then boot it from the discovery ISO: `bmc --url $BOOT_URL/<iso> boot-iso`.
- [ ] **B5. Approve and label the Agents.** `infra/update-agents.yaml` in oac-infra, or by hand (6.2). Not yet run for real.
- [ ] **B6. Merge the `hosted-clusters` entry**, then:

```
KUBECONFIG=$HUB oc -n clusters get hostedcluster,nodepool     # Available, all nodes, about an hour
```
- [ ] **B7. Get its admin kubeconfig** (keep it out of repos):

```
umask 077; W0=$(mktemp)
KUBECONFIG=$HUB oc -n clusters extract secret/<cluster>-admin-kubeconfig --keys=kubeconfig --to=- > $W0
```
- [ ] **B8. Check a new worker:** one default route via `br-ex`, `br-storage` with its port, one nameserver, LUKS and Tang, FIPS. The `oc debug` block in 6.3.
- [ ] **B9. Its compliance values and audit forwarding.** **By hand**, 6.5: `values/<hub>/<cluster>/`, `auditWriters.clusters`, the etcd-backup `hostedClusters` list.
- [ ] **B10. ACS:**

```
cd $OAT/oac-apps
HUB_KUBECONFIG=$HUB KUBECONFIG=$W0 CLUSTER_NAME=<cluster> bootstrap/setup-acs.sh
```
- [ ] **B11. Scan and verify:**

```
HUB_KUBECONFIG=$HUB KUBECONFIG=$W0 $OAT/oac-apps/compliance/tests/verify.sh
```
Expect: two known rules, `cluster-wide-proxy-set` and `configure-network-policies-namespaces` (6.6). Then `rm -P $W0`.

---

## C. A worker added to a hub

The long form of this part, one action per step, is [STEPS-HUB-WORKER.md](STEPS-HUB-WORKER.md).

Add the new node before retiring any old one.

- [ ] **C1. Name it in the three lists and merge** (13.1): `vars.yml` (oac-infra), `portworx.yaml` `nodes:` (oac-apps), the hardware table. Merge **before** it boots. Then:

```
$OAT/oac-infra/compliance/tools/check-node-lists.py <hub> --infra $OAT/oac-infra --apps $OAT/oac-apps
```
- [ ] **C2. Switch ports** for the node's VLANs, an ansible-switches PR that a person runs. **By hand.**
- [ ] **C3. Wipe it** as A4. Read the disks back if the `RECORD` lines are lost (13.2).
- [ ] **C4. Render and apply the LVM disk MachineConfig.** This reboots every worker, one at a time:

```
KUBECONFIG=$HUB $OAT/oac-infra/hub-images/render-lvms-disk-mc.py <hub>            # the diff
KUBECONFIG=$HUB $OAT/oac-infra/hub-images/render-lvms-disk-mc.py <hub> --apply
```
Expect: the diff is only the node lines you changed. Skip it and the node joins with a blank LVM disk. A worker whose DHCP lease changed fails CRI-O once on its reboot: restart it (13.6).

- [ ] **C5. Boot the node from the hub's discovery ISO** (B3 and B4 without the Agent steps). It comes up in a live environment; `ssh core@<ip>`.
- [ ] **C6. The worker ignition**, fetched from the machine-config server **with the Accept header**, plus the hostname:

```
curl -k -H 'Accept: application/vnd.coreos.ignition+json; version=3.2.0' \
  https://api.<hub domain>:22623/config/worker -o worker.ign
jq '.storage.files += [{"path":"/etc/hostname","mode":420,"overwrite":true,
  "contents":{"source":"data:,<hostname>%0A"}}]' worker.ign > node.ign
```
Expect: a non-empty file. It holds the cluster's secrets: keep it private and shred it after.

- [ ] **C7. Install** to the install disk **by WWN**, never `/dev/sdX`:

```
scp node.ign core@<ip>:/tmp/node.ign
ssh core@<ip> 'sudo coreos-installer install --ignition-file /tmp/node.ign \
  /dev/disk/by-id/wwn-0x<install disk wwn>; sudo shred -u /tmp/node.ign'
```
Expect: `Install complete.` Then `shred -u` the local copy.

- [ ] **C8. First boot from disk:**

```
bmc eject-media
bmc boot-disk-once
ssh core@<ip> sudo systemctl reboot
```
- [ ] **C9. Approve its CSRs:**

```
KUBECONFIG=$HUB $OAT/oac-infra/compliance/tools/approve-node-csrs.sh --apply --wait <node>
```
Expect: `all named nodes Ready`. Run it again for any worker whose address changed.

- [ ] **C10. The five checks** (13.6): LUKS and Tang on both disks, `/dev/mapper/lvms` and `vg0`, one default route via `br-ex`, `br-storage` with its port and an address (`oc get nns <node>`), and the FlashBlade management address from a pod attached to `storage-network`.

- [ ] **C11. Retire the old node**, only after C10 passes on the new one. Name every outgoing node on every step:

```
R=$OAT/oac-infra/compliance/tools/retire-workers.sh
KUBECONFIG=$HUB $R plan <node>
KUBECONFIG=$HUB $R cordon <node> --apply
KUBECONFIG=$HUB $R move-etcd <node> --apply
KUBECONFIG=$HUB $R drain <node> --apply
bmc poweroff                                   # then wait for NotReady
KUBECONFIG=$HUB $R delete-node <node> --apply
```
- [ ] **C12. Take the old node out of the lists**, one PR each, and release its switch ports.
- [ ] **C13. Re-initialise AIDE** after a node was added or removed: `aide-reinit.sh --all --apply`.

## D. A VM-backed hosted cluster

The long form of this part is STEPS-VM-HOSTED-CLUSTER.md (`oac-apps/compliance/docs/STEPS-VM-HOSTED-CLUSTER.md`).
Only after the hub **and the hypervisor** pass `verify.sh`. There are no switch,
`oac-infra`, wipe or Agent steps: the workers are VMs.

- [ ] **D1. Decide** the name, the hypervisor, the pools (**always one pool that stays up**, no GPUs), three non-overlapping networks and two addresses: the API address from the hub's pool, the ingress address from the **hypervisor's** pool.
- [ ] **D2. Requests, in parallel:** a Keycloak client (secret at `cluster/<hub>/hostedcluster/<cluster>/keycloak-oidc`, property `client_secret`) and the `moc-aws` roles. Leave the moc-aws PR **unmerged** until D8.
- [ ] **D3. Check the hub reaches the hypervisor:** `KUBECONFIG=$HUB oc -n clusters get secret <hyp>-kubeconfig`. If missing, this is the hypervisor's first VM cluster: add it to the hub's `hcp-config.yaml` `hypervisorClusters`.
- [ ] **D4. On the hypervisor:** add the cluster to `hypervisor-cluster.yaml` `hostedClusters`, and its ingress pool, pinned and limited to `clusters-<cluster>`, to the hypervisor's `metallb.yaml`.
- [ ] **D5. The cluster's values**, copied from andalusia's: `platform.kubevirt`, pools, networks, pinned addresses, `evictionStrategy: None`, `hugepages: 1Gi` and `maxSurge: 0` on a GPU pool. **No disk encryption in the guest** (FlashBlade at rest): record it in `EXCEPTIONS.md`.
- [ ] **D6. Per-cluster component values** (nine files for andalusia). No Portworx or nfs-tls. GPU Operator in container mode, only if it has GPUs.
- [ ] **D7. Merge** the oac-apps PR. Watch `oc -n clusters get hostedcluster,nodepool` on the hub and `oc -n clusters-<cluster> get vm,vmi,svc` on the hypervisor. Expect the HostedCluster Available in about an hour.
- [ ] **D8. Kubeconfig, then OIDC keys** (`setup-oidc.sh -f -n`) as soon as the API answers, then merge the moc-aws PR.
- [ ] **D9. Check SSO:** the OAuth authorize URL must redirect to `sso.massopen.cloud`, not to `/login`.
- [ ] **D10. GPU pool, when needed:** `replicas: 0` to `1` in git. It costs money. Check the GPUs and run `vms/gpu/test-gpu-hosted-cluster.sh`. Scale back to 0 in git.
- [ ] **D11. The hypervisor's namespace** `clusters-<cluster>` needs a quota only (add it to the hypervisor's `namespace-guardrails-app.yaml`). Set `GPU_CLAIM_ALLOW_NS` to a regex naming every VM cluster's namespace for the hypervisor's `verify.sh`.
- [ ] **D12. ACS, scan, verify, baseline** as B9 to B11. **After every restart, re-initialise AIDE** in the guest.

If it shows the stock username and password login, or every Argo app reads `Unknown`: the cluster has no running worker. Check the VM on the hypervisor; a `Paused` VM is restarted with `virtctl restart`.

---

## Not yet run for real

Steps with no real run behind them yet: A16 and B10 (`setup-acs.sh`), B5
(`update-agents.yaml`), and the `--apply` of C4. Watch those first on the next
build. [RUNBOOK-AUTOMATION.md](RUNBOOK-AUTOMATION.md) section 6 has the rest.
