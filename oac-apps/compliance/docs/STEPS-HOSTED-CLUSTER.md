# Step by step: a compliant hosted workload cluster on a hub

> **Scope: compliant builds only.** This is for a compliant hub or cluster:
> FIPS, root disks encrypted over Tang, storage over TLS only, node hardening,
> and the compliance stack with its scans and `verify.sh`. It does not describe a
> standard hub or cluster. Steps that differ for one, such as leaving out the
> compliance marker or encryption, are not covered, and following these steps
> will turn the compliance parts on.

The long version of Part B of BUILD-CHECKLIST.md (`oac-infra/compliance/docs/BUILD-CHECKLIST.md`): a
cluster whose control plane runs on the hub and whose workers are bare-metal
nodes, from the decision to build it to a scanned, verified cluster. One step
is one action in one place. Each says **Where**, **Do** and **Done when**. The
reasons and the failure stories are in
HUB-AND-CLUSTER-RUNBOOK.md (`oac-infra/compliance/docs/HUB-AND-CLUSTER-RUNBOOK.md`) sections 5 and 6;
section numbers like 6.3 are its. It is written to follow
STEPS-HUB-BUILD.md (`oac-infra/compliance/docs/STEPS-HUB-BUILD.md`) and
[STEPS-HUB-COMPLIANCE.md](STEPS-HUB-COMPLIANCE.md), and the node-level steps
reuse STEPS-HUB-WORKER.md (`oac-infra/compliance/docs/STEPS-HUB-WORKER.md`).
A hosted cluster whose workers are VMs on another cluster is a different build:
see [STEPS-VM-HOSTED-CLUSTER.md](STEPS-VM-HOSTED-CLUSTER.md).

**This one has not been followed cold.** It was written from the runbook, the
repos as they are on 2026-12-18, and two real clusters' values
(`se-prod-workload0` and `compliant-dev-workload0`). Many of its middle steps
are by hand because no tool knows a cluster's values. Where a step says "not
checked", that is the part to watch.

## Before step 1

- The checklist's "Set up once" block, in the shell you will use for the whole
  job. `<hub>` is the hub, `<cluster>` the new cluster's name.
- **The hub passes `verify.sh`** with every FAIL fixed or on the known list, and
  its ACS Central is Available (the end of STEPS-HUB-COMPLIANCE.md). The hub
  holds the new cluster's control plane and its data, so it is shown hardened
  first. Check:

```
export KUBECONFIG=$HUB
oc -n openshift-gitops get applications.argoproj.io | grep -v 'Synced *Healthy'   # only the header
oc -n stackrox get central                                                        # Available
oc get validatingadmissionpolicybinding compliant-hosted-clusters \
  -o jsonpath='{.spec.validationActions}{"\n"}'                                    # ["Deny"]
```

- **The hub-side pieces for any hosted cluster exist** (runbook 5): the agent
  install service and the FIPS discovery image; the hub-wide values for hosted
  clusters in `hosted-clusters/<hub>/values.yaml`; Route 53 zones
  `hcp.<zone>` and `hcp-int.<zone>` with an external-dns user and secret
  prefixes; cert-manager allowed to answer DNS-01 there; wildcards to the
  hosted-clusters router; and, when the hub's apps certificate is publicly
  issued, `forwarder.remote.hubIngressCA: false` in the compliance values.
  They were part of building the hub. If one is missing, the cluster's control
  plane starts and then cannot be reached.
- **The hub's `router-hosted-clusters` Service holds its pinned MetalLB
  address.** If the Service and the pool were created in the same second at
  bootstrap, the Service can take an address from the default pool instead, and
  MetalLB never moves it: the agents then cannot download their ignition.
  Check `oc -n openshift-ingress get svc router-hosted-clusters`; if it is
  wrong, delete the Service and let the ingress operator recreate it.

**Done when:** all of that checks out.

## Part 1. Decide, and ask other teams

### Step 1. Decide the cluster

**Where:** a tracking issue in `CCI-MOC/MOC-issues`.

**Do:** write down:

- **The name.** It becomes the key for the cluster's values, its Secrets
  Manager paths, its DNS records, its Keycloak client and its ACS cluster name.
  Renaming later means touching all of them.
- **The pools:** a name, a replica count and a hardware class for each (for
  example `worker`, 2, Lenovo SD530).
- **The nodes:** which machines, their BMC addresses and serials, and their
  storage and cluster VLANs.
- **Whether it gets storage:** a FlashBlade realm is needed only if it does.
- **The OpenShift release** (channel and image).

**Done when:** each has an answer in the issue.

### Step 2. Open the requests, in parallel

**Where:** one PR in each repo. Link them from the issue and name a reviewer on
each.

| # | What | Repo | Done when |
|---|---|---|---|
| 2a | Cluster and storage VLANs on each node's ports, storage untagged, **no default route in the storage VLAN's DHCP**: see step 3 | `ansible-switches` | merged, and the playbook has been run |
| 2b | The nodes in the infra inventory, and the hardware record: see step 3 | `oac-infra` | merged |
| 2c | A Keycloak client for the cluster: the redirect URI is the HostedCluster's `oauthCallbackURLTemplate` with `mocsso` | `moc-keycloak` | merged, and the client's secret is in Secrets Manager at `cluster/<hub>/hostedcluster/<cluster>/keycloak-oidc`, property `client_secret` (not `cluster/<hub>/keycloak-oidc`, which is the hub's own client) |
| 2d | A FlashBlade realm, if the cluster gets storage | `everpure-moc` | merged, and its secret exists |
| 2e | Anything the cluster needs from `moc-aws` that a sibling has (roles for external-secrets and cert-manager, with the cluster's issuer) | `moc-aws` | open, **not merged** until step 12, after the OIDC keys are uploaded |

**Done when:** each PR is open. You can carry on with steps 3 to 7 while they
are in review. The Keycloak redirect URI depends on a value the HostedCluster
produces, so 2c may have to wait until step 10; check with a sibling's PR.

## Part 2. The workers

### Step 3. Ports, inventory and the hardware record

**Where:** `ansible-switches` and `oac-infra`.

**Do 3a (switches):** for each node, in the rack's two switch files
`host_vars/<switch>/interfaces.yaml`, give the node's port an access VLAN, as in
STEPS-HUB-WORKER.md step 4. A new workload cluster needs its **cluster network
and storage network** to exist first (a VLAN and a CIDR each, in
`group_vars/all/vlans.yaml` and the hardware document's Networks table): if
they do not, ask for them before the ports.

**Do 3b (inventory):** in `oac-infra` `infra/inventory/00hosts.yaml`, add a
group for the cluster, under the same parent as a sibling workload cluster.
Copy `se_prod_workload0` (the shape below), with the boot ISO set to the
**hub's discovery ISO** (step 5):

```yaml
        <cluster with underscores>:
          vars:
            cluster: <cluster>
            bm_management: bmc
            bmc_type: idrac
          children:
            <cluster with underscores>_compute:
              vars:
                bmc_type: lenovo
                virtual_media_method: redfish
                boot_image_url: "<boot server URL>/<cluster>-agent-discovery.iso"
              hosts:
                <cluster>-compute-0:
                  node_name: <NODE NAME, upper case>
                  bmc_addr: <bmc address>
                  mac_addr: <the discovery NIC's MAC, once known>
                  resource_class: lenovo-sd530
```

`mac_addr` can be left out until discovery reports it; `update-agents.yaml` then
finds the node's Agent by its BMC address. `resource_class` is the label the
cluster's pool will select on (step 8).

**Do 3c (record):** in `docs/hardware-and-network-configuration.md`, the node's
row in the per-model table and the cluster's two networks in the Networks
table, as in STEPS-HUB-BUILD.md step 8d.

**Done when:** both PRs are merged and the switch playbook has been run.

### Step 4. Wipe each node, with a record

**Where:** each node's BMC. Same procedure as steps 2 and 3 of
STEPS-HUB-WORKER.md (`oac-infra/compliance/docs/STEPS-HUB-WORKER.md`), with one difference: **a hosted
cluster's worker keeps its hardware RAID1** (it needs no second disk), so skip
the RAID-off step. The wipe covers the RAID volume.

**Do:** boot the wipe image, press Enter at the two prompts, keep the `RECORD`
lines, then `bmc eject-media`.

**Done when:** every node has `result=PASS` and `WIPE COMPLETE`, and the lines
are saved. Where they are saved is not settled (BUILD-REQUIREMENTS.md part 4).

### Step 5. Get the hub's discovery ISO and boot the nodes from it

**Where:** your shell with the hub's kubeconfig, then the boot server.

**Do:**

```
KUBECONFIG=$HUB oc get infraenv -n hardware-inventory hardware-inventory \
  -o jsonpath='{.status.isoDownloadURL}{"\n"}'
```

The URL carries a token: do not paste it anywhere. Download the ISO, copy it to
`/srv/boot` on the boot server through the build host under the name from step
3b (`<cluster>-agent-discovery.iso`), and **never overwrite an ISO that is
mounted**. Then for each node:

```
bmc --url $BOOT_URL/<cluster>-agent-discovery.iso boot-iso
```

If the BMC cannot mount a network ISO (an older Lenovo XCC firmware has no
`VirtualMedia.InsertMedia`), open the BMC's web console, mount the ISO there
with "Mount media from client" and keep that tab open until the Agent
registers, then do a one-time boot from CD over Redfish (runbook 6.2).

**Done when:**

```
KUBECONFIG=$HUB oc -n hardware-inventory get agents
```

lists one new Agent per node, `known-unbound` or `insufficient-unbound`, and their
hostnames are each discovery NIC's MAC with dashes.

### Step 6. Approve and label the Agents

**Where:** your shell, in the `oac-infra` checkout. **Never** approve Agents by
product name: when two clusters' nodes of the same model share the hub's
InfraEnv, a loop on the model name approves and labels the hub's own live
workers, and a NodePool can then bind and reinstall one (runbook 6.2).

**Do:** first read the list and check each new Agent's hostname against its
node's NIC MAC from `bmc inventory`:

```
KUBECONFIG=$HUB oc -n hardware-inventory get agents -o custom-columns=\
NAME:.metadata.name,HOST:.status.inventory.hostname,\
PRODUCT:.status.inventory.systemVendor.productName,\
APPROVED:.spec.approved,CLUSTER:.metadata.labels.massopen\\.cloud/cluster
```

Then label and approve with the playbook, limited to the cluster's group:

```
cd $OAT/oac-infra/infra
KUBECONFIG=$HUB ansible-playbook update-agents.yaml -l <cluster with underscores>
```

For each host it finds the Agent (by MAC if the inventory has one, otherwise by
BMC address), sets its hostname to the node's name lower-cased, labels it
`massopen.cloud/cluster=<cluster>` and `openstack/resource-class=<class>`, and
approves it. **`update-agents.yaml` has been run in check mode on four hosts but
never for real.** If you would rather do one Agent by hand:

```
oc -n hardware-inventory patch agent <name> --type merge -p '{"spec":{"approved":true}}'
oc -n hardware-inventory label agent <name> --overwrite \
  massopen.cloud/cluster=<cluster> openstack/resource-class=<class>
```

**Done when:** each new Agent shows `APPROVED true` and the right `CLUSTER`
label, and no other Agent's label or approval changed.

## Part 3. The cluster

### Step 7. Check the nodes are ready before the cluster exists

**Where:** the hub.

**Do:** the cluster's control plane starts the moment its `hosted-clusters`
entry merges, so the workers must be ready first.

```
oc -n hardware-inventory get agents -l massopen.cloud/cluster=<cluster>
```

**Done when:** every node you expect is there, approved and labelled. Do not
write the values yet if one is missing.

### Step 8. Write the cluster's values

**Where:** repo `CCI-MOC/oac-apps`, one PR, kept open and **not merged** until
step 9. Copy a sibling. **Every sibling is a virtualization cluster**
(`se-prod-workload0`, `se-staging-workload0`, `compliant-dev-workload0`: metallb,
virtualization, hypervisor, portworx labels), and nobody has built a general-worker-only
cluster, so remove what you do not want rather than add what is missing and change what the
cluster's name, networks and pools change. The commit message rules are in
STEPS-HUB-WORKER.md (`oac-infra/compliance/docs/STEPS-HUB-WORKER.md`) step 6.

**Do 8a:** create `hosted-clusters/<hub>/<cluster>/values.yaml`. The fields a
real one has (from `se-prod-workload0`; copy its comments too):

```yaml
clusterName: <cluster>
release:
  channel: stable-4.22                        # the channel from step 1
  image: quay.io/openshift-release-dev/ocp-release:<version>-multi
oauth:
  mocsso:
    enabled: true
services:
  APIServer:
    ipAddress: <the cluster's API address>
ingress:
  ipAddress: <the ingress address>
  poolAddress: <the ingress pool>
dns:
  enabled: true
  autoGenerate: true
  records:
    - name: api
      hostname: api.<cluster>.<zone>
      target: <API address>
    - name: api-int
      hostname: api-int.<cluster>.<zone>
      target: <API address>
nodePools:
  - name: worker
    replicas: <n>
    agentLabelSelector:
      openstack/resource-class: <class>        # the label from step 6
      massopen.cloud/cluster: <cluster>
    machineConfigs:
      - name: 80-storage-never-default         # one file per candidate storage NIC
        files:
          - path: /etc/NetworkManager/system-connections/<nic>.nmconnection
            mode: 0600
            contents: |
              [connection]
              id=<nic>
              type=ethernet
              interface-name=<nic>
              autoconnect-priority=10
              [ipv4]
              method=auto
              never-default=true
              ignore-auto-dns=true
              [ipv6]
              method=auto
              never-default=true
    kubeletConfig:
      podPidsLimit: 65536                      # for nodes with many cores (runbook 9, multus)
clusterLabels:
  massopen.cloud/feature-metallb: "true"       # which hub-side components this cluster gets;
  massopen.cloud/feature-portworx: "true"      # copy the sibling's and remove what you do not want
```

Rules that cost time before:

- **One storage NIC with `never-default`** (the `80-storage-never-default`
  entry), or a reboot can put `br-ex` on the wrong NIC. **List every candidate
  storage NIC the model could use**, as the sibling does (two names for the same
  SD530). What actually holds it after install is the cluster's NNCP, not this
  file (runbook 6.3), but this file is what makes the first boot right.
- **The `agentLabelSelector` must match only this cluster's Agents.** It is how
  a pool binds to hardware.
- **Root disk encryption is on by default** when the hub-level
  `hosted-clusters/<hub>/values.yaml` sets `rootDiskEncryption.clevis` (Tang
  servers and thumbprints): the chart gives every Agent pool a
  `98-root-luks-tang` entry. A pool opts out with `rootDiskEncryption: false`,
  and **a hub whose values do not set it builds unencrypted workers without
  saying so**. Check the hub's file has it (STEPS-HUB-BUILD.md step 17b). This
  applies only at a node's first boot and wipes the disk.
- Hold this PR until step 7 is done: Argo starts the control plane as soon as
  the entry exists.

**Do 8b:** under `values/<hub>/<cluster>/`, the per-cluster component values.
For `se-prod-workload0` these are `cert-manager`, `cluster-certificates`,
`external-secrets`, `metallb`, `nfs-tls`, `object-storage-proxy`,
`portworx`, `platform-hardening`, `compliance-operator`,
`namespace-guardrails-app`, `rhacs` and `user-projects`; that cluster is a
virtualisation cluster, so it also has (`openshift-virtualization`, `hypervisor-cluster`,
`connectivity-link`, `cluster-observability-operator`). Copy the ones the
sibling has for the same kind of cluster and change names, addresses, roles
and zones. **Storage on a hosted cluster is TLS-only from the first volume**,
as on the hub: `portworx.yaml` and `nfs-tls.yaml` go in together.

Files that carry cluster-specific data and must be changed: `external-secrets`
(`roleArn` `eso-<cluster>`), `cert-manager` (`roleArn` `cert-manager-<cluster>`),
`cluster-certificates` (`clusterDomain`), `metallb` (`addressPools`), `rhacs`
(`securedCluster.clusterName`) and `platform-hardening` (banner text). Which
hub-side components a cluster gets is set by its `clusterLabels`
(`massopen.cloud/feature-*`: gpu, github-oauth, portworx, virtualization,
rossoctl, hypervisor, metallb, connectivity-link), which patch-operator puts on
the ManagedCluster: check with `oc get managedcluster <cluster> --show-labels`.
The API and ingress addresses come from the hub's network record
(`docs/network-inventory-and-configuration.md` in oac-apps) and must be free and
inside the hub's cluster network. `<zone>` in the DNS records is the hub's
`baseDomain`; the real `compliant-dev-workload0` has no `dns.records`, only
`dns.enabled` and `dns.autoGenerate`, so the two records may not be needed
(not checked).

**Done when:** the PR is open and its checks pass. The `rhacs` file is the same
one step 13 item 2 mentions: write it here. Not checked: which of these
files a first cluster can leave out (all are optional to Argo, which ignores a
missing one).

### Step 9. Merge the cluster entry

**Where:** the oac-apps PR from step 8.

**Do:** merge it. Argo creates the HostedCluster and NodePool, and the hub's
admission policy checks them. If the sync fails with a
`compliant-hosted-clusters` message, **fix the values, not the policy**.

```
KUBECONFIG=$HUB oc -n clusters get hostedcluster <cluster> \
  -o jsonpath='{.spec.fips} {.spec.configuration.apiServer.audit.profile}{"\n"}'   # true WriteRequestBodies
KUBECONFIG=$HUB oc -n clusters get hostedcluster,nodepool
```

**Done when:** the HostedCluster is `Available` and the NodePool shows all its
nodes, which takes about an hour.

### Step 10. Get the cluster's kubeconfig and check its nodes

**Where:** your shell. The kubeconfig is a credential: keep it out of every
repo and delete it when done.

**Do:**

```
umask 077; W0=$(mktemp)
KUBECONFIG=$HUB oc -n clusters extract secret/<cluster>-admin-kubeconfig --keys=kubeconfig --to=- > $W0
KUBECONFIG=$W0 oc get nodes
```

**Done when:** every node is `Ready`. If you were waiting on the Keycloak
redirect (step 2c), read the real value now:
`KUBECONFIG=$HUB oc -n clusters get hostedcluster <cluster> -o jsonpath='{.status.oauthCallbackURLTemplate}'`.

### Step 11. Check each new worker

**Where:** each node, with `oc debug`. **Four things, and three of them are
silent when wrong.**

**Do:** use the checks in runbook 6.3 ("Check the new worker before moving
on"):

```
KUBECONFIG=$W0 oc debug node/<node> -q --image=registry.access.redhat.com/ubi9/ubi-minimal \
  -- chroot /host /bin/bash -c '
ip -4 route show default
ip -br -4 addr show | grep -E "br-ex|br-storage"
ls /sys/class/net/br-storage/brif/
grep -c nameserver /etc/resolv.conf
cat /proc/sys/crypto/fips_enabled'
```

**Done when:**
- **exactly one default route**, via `br-ex` (two means the storage port took
  one from DHCP);
- `br-storage` exists, has the storage NIC as a port, and has an address;
- the storage port adds no nameserver: check
  `nmcli -g ipv4.never-default,ipv4.ignore-auto-dns connection show br-storage`
  prints `yes` twice (read the bridge's settings, not the port's);
- `fips_enabled` is `1`.

Also check **root LUKS over Tang**: `verify.sh -t t19` against the cluster, or
`oc -n clusters get nodepool <pool> -o jsonpath='{.spec.config[*].name}'` listing
`98-root-luks-tang`. A pool without it installs unencrypted, and the usual
`clevis luks list` prints nothing, which reads like a pass.

Two addresses change after install and are expected: the machine-network
address (take it from `oc get node <name> -o jsonpath='{.status.addresses}'`,
not from the Agent inventory) and the storage address when the NIC joins the
bridge. Do not record the pre-bridge storage address anywhere.

### Step 12. Upload the OIDC keys, check certificates and login

**Where:** your shell.

**Do:**

```
aws sso login --profile $CO
cd $OAT/oac-apps
KUBECONFIG=$W0 AWS_PROFILE=$CO CLUSTER_NAME=<cluster> bootstrap/setup-oidc.sh -f -n
curl -s https://oac-clusters-oidc.s3.us-east-1.amazonaws.com/<cluster>/.well-known/openid-configuration | jq .issuer
```

`-n` skips setting the issuer, which HyperShift sets itself. Upload the keys
before external-secrets and cert-manager need AWS, or cert-manager backs off
and the ingress certificate is not issued. Then have the `moc-aws` PR from
step 2e merged and applied, as in step 16 of STEPS-HUB-BUILD.md.

```
KUBECONFIG=$W0 oc get clustersecretstore,clusterissuer          # Valid, Ready
KUBECONFIG=$W0 oc -n openshift-ingress get certificate          # Ready within a few minutes
```

**Done when:** the issuer prints, the stores and issuers are Valid and Ready,
and the ingress certificate is Ready. SSO needs nothing beyond the Keycloak
client and `oauth.mocsso.enabled: true`; HyperShift removes kubeadmin once
oauth-openshift is up. The OAuth route is internal: log in over the VPN.

## Part 4. Compliance

### Step 13. The cluster's compliance values and audit forwarding

**Where:** repo `CCI-MOC/oac-apps`, a PR.

**Do:** the cluster is in the hub's `all-managed-clusters` placement and the hub
has the marker (`hosted-clusters/<hub>/compliance.yaml`), so the
`compliance-clusters` ApplicationSet deploys compliance-operator, file-integrity,
platform-hardening, rhacs, audit-logging and namespace-guardrails-app to it as
soon as it joins; `nfs-tls` comes with the portworx label. Hub-wide values for
those are in `values/<hub>/hosted-clusters/<component>.yaml`. What is left is
per cluster:

1. **Its values**, if it needs any beyond the hub-wide ones:
   `values/<hub>/<cluster>/<component>.yaml`. A new operator namespace brings
   `resource-requests-quota` and the limits rules with it until its guardrails
   are added to `namespace-guardrails-app.yaml`.
2. **`securedCluster.clusterName: <cluster>`** in the cluster's `rhacs.yaml`.
3. **The hub's own lists**, in `values/<hub>/local-cluster/`. Add the cluster to:
   - `audit-logging.yaml`: `auditWriters.clusters`, and `logAlerts.ruleNamespaces`
     (`clusters-<cluster>`);
   - `etcd-backup.yaml`: `hostedClusters`, which gives it a nightly snapshot
     CronJob on the hub;
   - `namespace-guardrails-app.yaml`: two entries, `<cluster>` and
     `klusterlet-<cluster>`, each with a quota;
   - `platform-hardening.yaml`: `routeAnnotations.rateLimit.clusters` and
     `ipAllowlists.vpn.clusters`;
   - and, if it gets FlashBlade object storage, `kustomize/pure-cosi/overlays/<cluster>/`.
   Copy how the hub lists a sibling in each.

**Done when:** the PR is merged and
`KUBECONFIG=$W0 oc -n openshift-logging get clusterlogforwarder` is `Ready`. If
an Argo app for the cluster goes Unknown after guardrails sync, look at the
runbook's note in 6.5.

### Step 14. Register the cluster with ACS

**Where:** your shell, in a current `oac-apps` checkout (`git checkout main &&
git pull`).

**Do:**

```
cd $OAT/oac-apps
HUB_KUBECONFIG=$HUB KUBECONFIG=$W0 CLUSTER_NAME=<cluster> bootstrap/setup-acs.sh
```

This generates an init bundle on the **hub's** Central and applies it to the
**cluster**. **This is the only place the automated registration path can be
tested**: a cluster registration secret is refused for a cluster Central already
knows (MOC-issues #830). Decide before registering whether to try that route
instead; once the cluster is registered the choice is gone.

**Done when:** the script prints `SecuredCluster is Available.` It stops with an error
if the rhacs operator is not installed yet: wait for its CSV on the cluster
(`KUBECONFIG=$W0 oc -n rhacs-operator get csv`) after step 13, then run it again.
If it says the
SecuredCluster is tainted, run it again too: it is safe to repeat.
`setup-acs.sh` has not been run on a real cluster.

### Step 15. Scan, verify, keep the baseline, delete the kubeconfig

**Where:** your shell.

**Do:**

```
for s in $(KUBECONFIG=$W0 oc -n openshift-compliance get compliancescans -o name); do
  KUBECONFIG=$W0 oc -n openshift-compliance annotate $s compliance.openshift.io/rescan= --overwrite
done
KUBECONFIG=$W0 oc -n openshift-compliance get compliancescans              # wait: all DONE
cd $OAT/oac-apps/compliance/tests
HUB_KUBECONFIG=$HUB KUBECONFIG=$W0 ./verify.sh
```

`HUB_KUBECONFIG` is needed: a hosted cluster's control-plane checks, its Central
and its etcd backups are all read from the hub.

**Done when:** you see **two distinct failing rules**, as on
compliant-dev-workload0: `cluster-wide-proxy-set` (the same plan-of-action item
as the hub) and `configure-network-policies-namespaces` (namespaces whose
traffic has not been measured yet). Anything else is new: find out why.
The etcd-backup check fails until the cluster's first nightly snapshot has run
(02:30 UTC). A `t19` failure such as `unencrypted filesystem(s): /dev/sdb
ddf_raid_member` is **not** expected: it is old RAID metadata on a reused data
disk, and the fix is `mdadm --stop` and `wipefs` on that disk (runbook 6.2).

Then keep the first results as the cluster's baseline:

```
HUB_KUBECONFIG=$HUB KUBECONFIG=$W0 ./verify.sh --save-baseline
rm -P $W0
```

and commit the `baseline-<cluster>.txt` it writes in `compliance/tests/`, next to `verify.sh`. The file holds per-scan fail
counts, not rule names.

## What you have now

A hosted cluster with its control plane on the hub, workers installed over Tang,
the compliance stack running, ACS registered, and a baseline recorded. To add
or retire a worker on it later, use the hub-worker steps with the cluster's own
pool. Rebuilding a cluster under its own name is runbook 6.7.

## Parts of this still by hand, and why

- **Steps 1, 3, 8 and 13** are decisions and text in files; no tool knows a
  cluster's values.
- **Step 2** is other teams' work.
- **Step 6** is a playbook that has only been run in check mode.
- **Step 14** is a script that has not been run on a real cluster.
- **Steps 4 and 15's records** have no agreed home.
