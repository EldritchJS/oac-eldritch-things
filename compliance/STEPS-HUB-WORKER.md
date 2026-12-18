# Step by step: add a worker to a compliant hub, and retire one

> **Scope: compliant builds only.** This is for a compliant hub or cluster:
> FIPS, root disks encrypted over Tang, storage over TLS only, node hardening,
> and the compliance stack with its scans and `verify.sh`. It does not describe a
> standard hub or cluster. Steps that differ for one, such as leaving out the
> compliance marker or encryption, are not covered, and following these steps
> will turn the compliance parts on.

The long version of Part C of [BUILD-CHECKLIST.md](BUILD-CHECKLIST.md). One
step is one action in one place. Each says **Where** (the repo and file, or
the machine), **Do**, and **Done when**, so nobody carries on from a
half-finished step. The reasons and the failure stories are in
[HUB-AND-CLUSTER-RUNBOOK.md](HUB-AND-CLUSTER-RUNBOOK.md) section 13; section
numbers like 13.3 are its.

Worked from the 2026-12-18 add and retire of a test worker on
compliant-dev-infra. **Values in `<angle brackets>` are yours to fill in.**
Real examples are the merged PRs named in each step.

**This is the first of these.** It was written from the commands and PRs of
that test, and has not yet been followed cold by someone who was not there.
Where a step says "not checked", that is the part to watch.

## Before step 1

- Do the checklist's "Set up once" block (`OAT`, `BUILD_HOST`, `BOOT_URL`,
  `BMCPW`, `KUBE_PATH`, `HUB`, `SM`, `CO` and the `bmc` helper) in the shell you
  will use for the whole job.
- `<hub>` below is the hub's name, for example `compliant-dev-infra`. `<node>`
  is the hostname you will give the node, lower case, for example
  `moc-r4pcc06u19-n02` (rack, unit and node, as in the hardware table).
- Everything under "Access" in [BUILD-REQUIREMENTS.md](BUILD-REQUIREMENTS.md)
  part 1. The ones this job leans on: write access to oac-infra, oac-apps and
  ansible-switches; the BMC password file; AWS access to the hub's
  kubeconfig.
- **The hub must be healthy first.** Read-only check, all of it:

```
KUBECONFIG=$HUB oc get nodes                    # every node Ready
KUBECONFIG=$HUB oc get mcp                      # master and worker: UPDATED True, DEGRADED False
KUBECONFIG=$HUB oc get co | grep -v 'True *False *False'   # prints only the header, or nothing
```

**Done when:** all three are clean. Fix the hub first if they are not: the
steps below roll the worker pool, which will not start on an unhealthy hub.

## Part 1. Add the worker

### Step 1. Work out which node it is

**Where:** your shell.

**Do:** note the node's BMC address and serial number (from the hardware
table, or the label on the chassis), then read its identity from the BMC:

```
BMC=<bmc address>; SERIAL=<serial number>; LINE=<the line of $BMCPW for that BMC's network; the labels in the file say which>
bmc status
bmc inventory
```

`bmc` refuses to act unless the BMC's serial matches `SERIAL`, so a wrong
address cannot touch another machine. Write down from `inventory`: each NIC's
MAC and which have link. It lists drives by model, size and health only, not
serial; you read the serials in step 3.

**Done when:** `bmc status` prints `PowerState=...` and `Health=OK`, and you
have the NIC MACs written down. **Not checked:** which NIC carries the cluster
VLAN; compare the links `inventory` shows with the hardware table by eye.

### Step 2. Turn the hardware RAID off (hub workers only)

**Where:** the node's BMC, from your shell. A hub worker's two M.2 drives must
be separate disks: one for the system, one for LVM. A hosted-cluster worker
keeps RAID1, so skip this step for those (runbook 6.2).

**Do:** there is no tool for this; it is two raw Redfish calls (runbook 6.2,
"Turning it off needs no console"). Check the node's identity first with
`bmc status`. Then, with the password kept off the command line (the file's
line for this BMC, label removed):

```
B=https://$BMC/redfish/v1/Systems/1
PW=$(sed -n "${LINE}p" "$BMCPW" | sed 's/^[^:]*: *//')
printf 'user = "root:%s"\n' "$PW" | curl -sk -K - -X PATCH $B/Bios/Pending \
  -H 'Content-Type: application/json' \
  -d '{"Attributes":{"M2MirroringKitConfigurationUtility__Slot7_Delete":"Yes"}}'
printf 'user = "root:%s"\n' "$PW" | curl -sk -K - -X POST $B/Actions/ComputerSystem.Reset \
  -H 'Content-Type: application/json' -d '{"ResetType":"ForceRestart"}'
unset PW
```

This is the runbook's two commands with the password moved to curl's stdin;
it has not been run in exactly this form. The flag is applied at the restart.

**Done when:** after the restart, step 3's shell shows two separate drives of
about 447 GB. Do not wait for Redfish to stop listing the volume: it keeps
listing it after it is gone (runbook 6.2).

### Step 3. Wipe the disks and keep the record

**Where:** the node's console, through its BMC. Do this before anything is
installed on reused hardware (NIST 800-171 3.8.3).

**Do:**

```
bmc --url $BOOT_URL/<wipe iso> boot-iso
```

`<wipe iso>` is the wipe image's name on the boot server (it was
`wipe-clear2.iso` on 2026-12-18; `oac-infra` `wipe/build.sh` builds `wipe.iso`).
Open the console from the node's BMC web page (on a Lenovo XCC, Remote
Console). At the console press Enter at the GRUB menu, then Enter at "Press Enter to
wipe N disk(s)". It writes zeros to every disk, reads each back, and prints a
`RECORD` line per disk. About 21 minutes for two disks. The console blanks
when idle (tap Shift). If it is black from the start, check you opened the
console on this node's BMC address and not a neighbour's.

**Done when:** the console shows `result=PASS` for every disk and
`WIPE COMPLETE`. **Copy those lines now** into the node's record (where the
record is kept is an open decision: BUILD-REQUIREMENTS.md part 4). If you lose
them, boot the image again, type any letter at the prompt to get a shell
without wiping, and read the disks back (runbook 13.2).

Then, in that same shell, read the disks' identifiers; you need them in
step 5:

```
ls -l /dev/disk/by-id/ | grep wwn-      # each disk's WWN, and which sdX it is
lsblk -d -o NAME,SIZE,SERIAL
```

Write down, for **each** disk, its WWN and its serial, and say which will hold
LVM data (its WWN is `lvms_drive_wwn`) and which the system (its serial is
`install_drive_serial`; step 10 needs its WWN). The shell has no `/usr/sbin` on its PATH, so `ip`
is not found; use `ls /sys/class/net`.

Finally: `bmc eject-media`.

### Step 4. Claim the switch ports

**Where:** repo `CCI-MOC/ansible-switches`. A person has to run the playbook
after this merges, so start it now.

**Do:** the node's two NICs plug into the rack's two top-of-rack switches.
Find the node's lines by its name in
`host_vars/<switch>/interfaces.yaml`, one file per switch, and give each
port an access VLAN. Switch A carries the node's first NIC and B its second:
the VLANs are the hardware table's `NIC1` and `NIC2` values for a sibling in
the same rack (in PR #177, 219 on A and 2317 on B, as in the table). The merged
example is PR #177. Each file changes like
this (one port per switch, with the VLAN for that switch):

```yaml
  Ethernet1/10/2:
    enabled: true
    description: "<node, upper case>-A <short purpose>"
    portmode: "access"
    untagged: <vlan for this switch>
```

Open a PR to ansible-switches, with a one-line body that says what node and
why. Reviewers there: naved001 and hakasapl. Ask them who runs the playbook.

**Done when:** the PR is merged and they have confirmed the playbook ran. The
node cannot get its address until then.

### Step 5. Name the node in the oac-infra lists

**Where:** repo `CCI-MOC/oac-infra`, one PR, three files. The merged example is
PR #69, which predates 5c: it changed only 5a and 5b.

**Do 5a:** in `hub-images/group_vars/<hub>/vars.yml`, add an entry at the end
of `workers:`, matching its neighbours' indentation:

```yaml
  # <node> (BMC <address>, serial <serial>). One line on why it exists.
  - hostname: "<node>"
    ip: "<its address on the cluster network>"
    mac: "<the cluster NIC's MAC from step 1>"
    install_drive_serial: "<serial of the system disk from step 3>"
    lvms_drive_wwn: "<WWN of the LVM disk from step 3>"
```

**Quote the WWN.** Unquoted, `0x500a...` is read as a number and rendered back
in decimal. `ip` is only the address the node gets at install, which you do not know
before it boots: use its DHCP reservation if there is one, otherwise an
address in the machine network, and correct it later. It can change. Match the neighbours' format exactly: the checking tool in
step 6 reads this file.

**Do 5b:** in `docs/hardware-and-network-configuration.md`, find the node's row
and fill its VLAN and purpose columns:

```
| <NODE> | <model> | <bmc address> | NIC1: <vlan>, NIC2: <vlan> | <purpose> |
```

**Do 5c:** in `infra/inventory/00hosts.yaml`, add the node to the hub's compute
group (for compliant-dev-infra, `compliant_dev_infra_compute`), under `hosts:`,
with the next number in that group's sequence:

```yaml
                <hub>-compute-<next number>:
                  node_name: <NODE, upper case>
                  bmc_addr: <bmc address>
```

Every cluster's running nodes are already listed in this file, and the group's
`boot_image_url` is already the same ISO the running workers have, so this adds
no new risk. The file's own precedent is adding nodes before they boot (se-prod
workload0's two nodes, 2026-12-15). `mac_addr` is optional; `update-agents.yaml`
needs it for hosted-cluster workers, not for a hub worker. The repo's own
docs run these playbooks limited to a group (`ansible-playbook boot-image.yaml
-l <group>`), and unlimited runs are not described anywhere; do the same.

**Done when:** the PR is open and its checks pass. Reviewers for oac-infra:
tzumainn, naved001, larsks, DanNiESh, computate, schwesig, memalhot. Do not
merge yet; step 7 needs it merged **before** the node boots as a node, so
merge it after step 6 passes.

### Step 6. Name the node in oac-apps

**Where:** repo `CCI-MOC/oac-apps`, a separate PR. The merged example is PR
#456.

**Do:** in `values/<hub>/local-cluster/portworx.yaml`, add to `nodes:`:

```yaml
  - name: <node>
    interface: <the storage NIC's name on that node>
```

The interface name is **not the same on every machine**, even within one
batch. On 2026-12-18 all five se-prod-hub workers use `ens5f1np1`, and two of
compliant-dev-infra's three do (the third, in a different slot, uses
`ens6f1np1`). Copy a sibling's value only if the node has the same model and the
same card in the same slot. After the node joins (step 12) you check it, and
if it is wrong you fix it by another small PR. A missing or wrong entry looks
fine: the storage bridge is created with no port.

oac-apps lints every commit message (`.commitlintrc.js`, run by CI): a subject
of at most 60 characters, a blank line, a body that is not empty, and body
lines of at most 75 characters.

**Done when:** the PR is open and its checks are green.

Now check the three lists agree (the third is the hardware document, edited in
5b), with both PRs' branches checked out:

```
$OAT/oac-eldritch-things/tools/check-node-lists.py <hub> --infra $OAT/oac-infra --apps $OAT/oac-apps
```

**Done when:** it reports no disagreement (it compares `vars.yml`, `00hosts.yaml`,
`portworx.yaml` and the hardware table). Then get both PRs
approved and merged. Step 7 is the first that changes the cluster.

### Step 7. Render the LVM-disk MachineConfig, and apply it

**Where:** the hub. This is the step that is easiest to skip and does the most
damage if skipped: the node joins `Ready` with its LVM disk blank, because the
script that sets up the disk has no line for its name.

**Do:** with oac-infra updated to the merge of step 5:

```
git -C $OAT/oac-infra checkout main && git -C $OAT/oac-infra pull
KUBECONFIG=$HUB $OAT/oac-infra/hub-images/render-lvms-disk-mc.py <hub>
```

That is a plan. It prints a diff of the live `98-worker-lvms-disk`
MachineConfig against what `vars.yml` now renders.

**Done when:** the diff is **only** the new node's `WWN=` line (and any Tang
pin that `vars.yml` has gained). If it shows more, stop and find out why.

Then apply it. **This rolls the whole worker pool, one node at a time, with a
reboot each**, so agree the time first:

```
KUBECONFIG=$HUB $OAT/oac-infra/hub-images/render-lvms-disk-mc.py <hub> --apply
KUBECONFIG=$HUB oc get mcp worker -w
```

**Done when:** `UPDATED True` and `DEGRADED False` and every existing worker
`Ready`. A worker whose address changed on reboot can fail once with CRI-O
(`bind: cannot assign requested address`, console: "Failed to start Container
Runtime Interface for OCI"); restart it from the BMC. Then approve its new
serving certificate (step 11 does the same for the new node).

### Step 8. Get the worker ignition

**Where:** a shell that can reach the hub's machine-config server (port 22623).
`<cluster_domain_name>` and `<base_domain>` are in the hub's `vars.yml`. Not
checked: which machine has the route.

**Do:**

```
curl -k -H 'Accept: application/vnd.coreos.ignition+json; version=3.2.0' \
  https://api.<cluster_domain_name>.<base_domain>:22623/config/worker -o worker.ign
jq '.storage.files += [{"path":"/etc/hostname","mode":420,"overwrite":true,
  "contents":{"source":"data:,<node>%0A"}}]' worker.ign > node.ign
```

The `Accept` header is not optional: without it the server returns HTTP 500
and zero bytes. The hostname goes in because `coreos-installer` has no
hostname flag, and the name is both the node's name and what step 7's script
matches on.

**Done when:** `node.ign` is non-empty. **It contains the cluster's secrets**:
keep it in a private directory, outside every repo, and delete it after
step 10 (`shred -u`).

### Step 9. Boot the node into a live environment

**Where:** the node's BMC. The live environment is the hub's discovery ISO, so
the installer is available. Its download URL carries a token: do not paste it
anywhere.

**Do:**

```
KUBECONFIG=$HUB oc get infraenv -n hardware-inventory hardware-inventory \
  -o jsonpath='{.status.isoDownloadURL}{"\n"}'
```

Download the ISO (some BMCs refuse to fetch that URL themselves), copy it into
`/srv/boot` on the boot server, under a new name, through the build host, and never overwrite
one that is mounted. Then:

```
bmc --url $BOOT_URL/<new iso name> boot-iso
```

**Done when:** you can `ssh core@<the node's address>` with the cluster's key (Secrets Manager `cluster/<hub>/sshkey`, field `privateKey`) (its address from the
DHCP lease; read it from the console) and `lsblk` shows its two disks.

### Step 10. Install to the system disk

**Where:** the node, over ssh.

**Do:**

```
scp node.ign core@<address>:/tmp/node.ign
ssh core@<address> 'sudo coreos-installer install --ignition-file /tmp/node.ign \
  /dev/disk/by-id/wwn-0x<system disk WWN>; sudo shred -u /tmp/node.ign'
shred -u node.ign worker.ign
```

**Never `/dev/sdX`.** The names change between the live environment and the
installed system, and bay order differs between chassis. The system disk's
WWN is the one in step 3 that is not the LVM disk's.

**Done when:** it says `Install complete.`

### Step 11. First boot from disk, and approve the node

**Where:** the node's BMC, then the hub.

**Do:**

```
bmc eject-media
bmc boot-disk-once
ssh core@<address> sudo systemctl reboot
```

The first boot after an install needs a one-time hard-disk override because the
installer creates no firmware boot entry. Then approve the node's certificate
requests. It makes two: the second appears only after the first is approved,
so use `--wait`:

```
KUBECONFIG=$HUB $OAT/oac-eldritch-things/tools/approve-node-csrs.sh --apply --wait <node>
```

**Done when:** the script reports the node `Ready`, and
`oc get nodes` lists it with the `worker` role. If it never appears, look at
the console: a node that fell back into the live ISO needs the override set
again.

If the node's address changes on a later reboot, run the same command again
for the new serving certificate.

### Step 12. The five checks

**Where:** the hub and the node. **`Ready` is not done**: all five of these can
be wrong while it says `Ready`. The commands are in runbook 13.6; each is
`Done when` the expected output holds.

1. **Both disks are LUKS2 and bound to Tang.** `cryptsetup luksDump` on each
   disk by WWN shows `Version: 2` and a clevis token.
2. **The LVM disk exists:** `/dev/mapper/lvms` is there, `lvms-disk` is
   active, and `vgs` shows `vg0`. If not, step 7 was not applied.
3. **One default route**, and it goes out through `br-ex`.
4. **`br-storage` has the uplink as a port and an address**
   (`oc get nns <node>`). An empty `br-storage` is `state: up` and looks fine.
   If the port is missing or has a different name from step 6, fix step 6's
   PR and re-check.
5. **The FlashBlade management address answers from a pod attached to the
   `storage-network` NAD.** Not from the host: the host has no route to it.
   Run a throwaway pod in the `portworx` namespace (or a scratch copy of the
   NAD if the quota is full).

**Done when:** all five pass. Do not retire anything until they do.

### Step 13. Tidy up

- On the node, run `efibootmgr` to list the firmware boot entries and delete
  stale ones inherited from previous owners with `efibootmgr -b <n> -B`
  (runbook 13.4).
- AIDE will flag every node after a node is added or removed. Check what
  changed, then re-initialise, one node at a time:
  `KUBECONFIG=$HUB $OAT/oac-eldritch-things/tools/aide-reinit.sh --all`
  (the plan), then the same with `--apply`. **`--all`** because a node change
  rewrites files on every node, and without it the script plans only for the
  nodes AIDE already reports `Failed` (runbook 13.8).
- Tell whoever tracks hardware that the node is in service.

**Done when:** `oc get fileintegritynodestatuses -n openshift-file-integrity`
shows `Succeeded` on every node.

## Part 2. Retire a worker

Only after Part 1 has passed all five checks on its replacement. Name **every
outgoing node on every command**.

### Step 14. Plan

```
R=$OAT/oac-eldritch-things/tools/retire-workers.sh
KUBECONFIG=$HUB $R plan <old node>
```

**Done when:** it says the retirement can start. It counts how many workers
stay against each hosted cluster's etcd members and names anything pinned to
the node. If it says a worker cannot go yet, add the replacement first.

### Step 15. Cordon, then move the etcd members, then drain

```
KUBECONFIG=$HUB $R cordon <old node> --apply
KUBECONFIG=$HUB $R move-etcd <old node> --apply
KUBECONFIG=$HUB $R drain <old node> --apply
```

Each refuses to run if the one before it is not done. Cordon first, or a
recreated etcd member schedules straight back onto the node.

**Done when:** `drain` finishes. Expect "Drain failed" in the MCO log every
minute if Loki is on the node: that is not a stuck drain.

### Step 16. Power off, then delete the node

**In this order.** If you delete the node while it is still running, it
re-registers uncordoned.

```
bmc poweroff        # with BMC, SERIAL and LINE set for the old node
KUBECONFIG=$HUB oc get node <old node>          # wait for NotReady
KUBECONFIG=$HUB $R delete-node <old node> --apply
```

**Done when:** the node is gone from `oc get nodes` and `bmc status` shows
`PowerState=Off`.

### Step 17. Take it out of the lists, and release its ports

One PR each, so each repo's reviewers see only their part:

- oac-infra: remove its entry from `vars.yml` and update its row in
  `docs/hardware-and-network-configuration.md`, and `infra/inventory/00hosts.yaml`.
- oac-apps: remove it from `portworx.yaml`. Until this merges the cluster
  carries a storage bridge description for hardware it no longer has.
- ansible-switches: return the two ports to what they were (the merged
  example is #178). Someone runs the playbook after it merges.

The next render of the LVM-disk MachineConfig (step 7, when the next node is
added) drops the old node's line; the live one keeps it until then, which
does no harm.

**Done when:** the three PRs are merged and `check-node-lists.py` reports no
disagreement.

### Step 18. AIDE once more

`aide-reinit.sh --all`, plan and then `--apply`, as in step 13.

**Done when:** `Succeeded` on every node.

## Parts of this still by hand, and why

- **Steps 1, 5, 6 and 17** are editing text in three repos and getting it
  reviewed. There is no tool that knows a node's values.
- **Step 3's record** has no agreed home yet.
- **Step 4 and the end of 17** need a person to run an ansible playbook.
- **Steps 8 to 10** (the install) are commands typed by hand. A script for
  them would be a reasonable next tool.
