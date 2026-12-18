# Step by step: build a compliant hub, up to a working cluster

> **Scope: compliant builds only.** This is for a compliant hub or cluster:
> FIPS, root disks encrypted over Tang, storage over TLS only, node hardening,
> and the compliance stack with its scans and `verify.sh`. It does not describe a
> standard hub or cluster. Steps that differ for one, such as leaving out the
> compliance marker or encryption, are not covered, and following these steps
> will turn the compliance parts on.

The long version of Part A of [BUILD-CHECKLIST.md](BUILD-CHECKLIST.md), from
the decision to build up to a hub that is installed, reachable, running Argo
CD and serving storage over TLS. Compliance (node hardening, AIDE, ACS, the
scans) is the next document, once this one has been read cold. One step is
one action in one place. Each says **Where**, **Do** and **Done when**. The
reasons and failure stories are in
[HUB-AND-CLUSTER-RUNBOOK.md](HUB-AND-CLUSTER-RUNBOOK.md) sections 1 to 4;
section numbers like 4.2 are its.

The style, and the corrections that came from reading the first of these
cold, are in [STEPS-HUB-WORKER.md](STEPS-HUB-WORKER.md). **This one has not
been followed cold.** It was written from the runbook, from the repos as they
are on 2026-12-18, and from the worker add. Where a step says "not checked",
that is the part to watch.

## Before step 1

- The checklist's "Set up once" block: `OAT`, `BUILD_HOST`, `BOOT_URL`,
  `BMCPW`, `KUBE_PATH`, `HUB`, `SM`, `CO` and the `bmc` helper, in the shell
  you will use for the whole job.
- The access in [BUILD-REQUIREMENTS.md](BUILD-REQUIREMENTS.md) part 1. The
  ones this job leans on: write access to oac-infra, oac-apps, moc-aws,
  moc-dns, everpure-moc, moc-keycloak and ansible-switches; an account on the
  FIPS build host; AWS SSO profiles; the BMC password file.
- `<hub>` is the hub's name, for example `se-prod-hub`. Throughout, `<zone>`
  is the hub's DNS zone and `<hub domain>` is `<cluster_domain_name>.<base_domain>`.

## Part 1. Decide, and ask other teams

### Step 1. Decide the things that cannot be changed later

**Where:** a tracking issue in `CCI-MOC/MOC-issues`. Write each answer there.

**Do:** decide and write down:

- **The hub's name,** ending `-hub` (not `-infra`). It is not a label: it is
  baked into the Secrets Manager paths under `cluster/<hub>/` (`kubeadmin`,
  `sshkey`, `portworx`, `nfs-tls-ca`, `keycloak-oidc`, `etcd-backup-volume`,
  `aws-oidc`, `hostedcluster/`, `pure-cosi` and more), `values/<hub>`,
  `hosted-clusters/<hub>`, `group_vars/<hub>`, `/srv/boot/<hub>...` on the boot
  server, a FlashBlade realm and the DNS zones. Renaming later means touching
  all of it across three teams.
- Which workloads hold CUI or ePHI, and so whether this hub is needed.
- The system-use notice text, the registry allowlist, and where audit and
  alerts go (or keep audit on the hub's Loki for now).
- The hardware (step 3).
- **Which Tang server the nodes unlock against** and whether it will be there
  in a year. Every node needs it at every boot. Not TPM.

**Done when:** each of those has an answer in the issue.

### Step 2. Open the requests to other teams, in parallel

**Where:** one PR in each repo below. Link all of them from the tracking
issue, and name a reviewer on each. Most take days.

**Do:** open these. The merged example for each is the PR number.

| # | What | Repo | Example | Done when |
|---|---|---|---|---|
| 2a | The hub's DNS zone in Route 53 | `moc-aws` | #54 | the zone exists |
| 2b | Delegate `<zone>` to it from internal DNS | `moc-dns` | #33 | `dig NS <zone>` answers with Route 53 |
| 2c | Records `api`, `api-int` and `*.apps` in the zone | `moc-aws` | #77 | they resolve on the VPN |
| 2d | A FlashBlade realm named after the hub | `everpure-moc` `realms.yaml` | #38 | merged |
| 2e | The FlashBlade admins run the realm playbook | `everpure-moc` | by hand | `cluster/<hub>/portworx` exists in Secrets Manager |
| 2f | A realm certificate **marked as a CA**, imported on the FlashBlade | on the FlashBlade | by hand | `<realm>::realm-cert` imported, and the `.crt` stored in Secrets Manager (`cluster/<hub>/nfs-tls-ca`) |
| 2g | Membership of `moc-aws-cluster-operators` for the hub's owner | `moc-aws` `sso-users.tf` | #60 | the ClusterOperator role appears |
| 2h | Cluster and storage VLANs on every node's ports, storage untagged, **no default route in the storage VLAN's DHCP** | `ansible-switches` | #148 | merged, the playbook has been run, and a node gets DHCP leases on both ports with one default route, via the cluster network |
| 2i | Nodes on the management network, inventory entries | `oac-infra` | #32 | nodes can ISO-boot |
| 2j | A Keycloak client for the hub, redirect `https://oauth-openshift.apps.<hub domain>/oauth2callback/mocsso` | `moc-keycloak` `main.tf` | #68 | merged, and `cluster/<hub>/keycloak-oidc` exists in Secrets Manager (step 17 needs it) |

**More in `moc-aws` than 2a to 2c.** A real hub (read from `se-prod-hub`) also
has: an `<hub>-external-dns` IAM user with its three policies
(`iam-users.tf`, `external-dns-policies.tf`); a cert-manager policy entry;
the External Secrets prefixes (`eso_readable_secret_prefixes` for the
external-dns user's secret, `eso_writable_secret_prefixes` for
`cluster/<hub>/hostedcluster/`); and, in the zone, an `s3` record and the
`hcp` and `hcp-int` wildcards as well as `api`, `api-int` and `*.apps`.
Without these, `external-dns-operator.yaml`, `hcp-config.yaml` and the
object-storage proxy in step 17 have nothing behind them. Ask for them in the
same PRs, and copy `se-prod-hub`'s entries.

Two details that cost time on earlier builds:

- The realm playbook gives a realm the FlashBlade's own self-signed
  certificate, which is `CA:FALSE`. Storage over TLS needs a CA-marked one
  (2f). Without it every S3 request returns 503 and NFS mounts refuse the
  handshake. Generate it with the `openssl` command in BUILD.md's NFS TLS
  notes, with the key made where it is imported, and import it through the
  FlashBlade API with an admin token (runbook 2.6).
- The storage VLAN must not hand out a gateway. When it did, its default route
  sometimes won in early boot, the node could not reach Tang, and it stayed
  at the disk unlock prompt.

**Done when:** every row's "Done when" holds. You can carry on with steps 3 to
9 while these are in review; 2a to 2c must be done before step 10.

### Step 3. Choose the hardware

**Where:** the tracking issue.

**Do:** three dedicated control-plane nodes and three workers, installed
together. **Not compact**: compact under FIPS is the one combination that
failed. Each node needs:

- a **second disk**: on every control-plane node for etcd, on every worker for
  LVM Storage (the hosted clusters' etcd);
- **Secure Boot off** (some Dell R440s would not boot the agent ISO with it
  on);
- the right boot mode (an FC430 sled in UEFI mode with no hard disk in its
  boot order dropped to GRUB; in legacy BIOS it installed);
- DHCP on both ports: cluster network on port 1, storage VLAN untagged on
  port 2.

Control-plane nodes: prefer recent, one- or two-socket hardware. Core count
alone is not grounds to reject one (MOC-issues #870).

**Done when:** you have six nodes that meet this, in writing.

### Step 4. Open the AWS identity PR, and do not merge it

**Where:** repo `CCI-MOC/moc-aws`.

**Do:** add an `openshift_oidc_clusters` entry for the hub, `eso-<hub>` and
`cert-manager-<hub>` roles, with cert-manager allowed in `<zone>`. The issuer
URL contains the cluster's name, so a renamed or rebuilt hub needs new entries.

**Done when:** the PR is open and its checks pass. **Do not merge until step
18.** AWS checks the issuer's documents when the provider is created, so
merging first fails with "Please check .well-known/openid-configuration" and
the apply has to be run again.

## Part 2. Prepare the nodes and the install files

### Step 5. Wipe every node, with a record

**Where:** each node's BMC. This is the same procedure as steps 2 and 3 of
[STEPS-HUB-WORKER.md](STEPS-HUB-WORKER.md), done for all six nodes.

**Do:** for each node: turn any hardware RAID off on the **workers** (a hub
worker needs two separate disks; leave RAID1 on for hosted-cluster workers
only), boot the wipe image, and keep the `RECORD` lines. Run the wipe on
several nodes at once if you have the consoles.

**Done when:** every node has `result=PASS` for every disk and `WIPE COMPLETE`,
and the lines are saved. Where they are saved is not settled
(BUILD-REQUIREMENTS.md part 4).

### Step 6. Read each node's details

**Where:** each node's console or shell, and its BMC.

**Do:** for each node, write down:

- the hostname you will give it (lower case, as in the rack: for example
  `moc-r4pcc06u01-n02`);
- the MAC of its port on the cluster network (`bmc inventory` lists MACs and
  link; it needs the node's BMC serial, which is on the chassis label or in the
  hardware table);
- the **serial** of its install disk;
- for a control-plane node, the **WWN** of the etcd disk (`etcd_drive_wwn`);
  for a worker, the WWN of the LVM disk (`lvms_drive_wwn`);
- its thread count (a note for later, not a setting).

Read the disks from the wipe image's shell:

```
ls -l /dev/disk/by-id/ | grep wwn-
lsblk -d -o NAME,SIZE,SERIAL
```

**Never record `/dev/sdX`**: names change between the live environment and
the installed system (on one node the install disk was `sda` in discovery and
`sdb` once installed). Use serials and WWNs.

The runbook also describes booting each node from a discovery ISO on the
boot server and reading `http://<node ip>/index.txt` for the same facts. The
generic `discovery.iso` does not boot R440s; they need `discovery-r440.iso`.
Not checked: that either ISO is still on the boot server.

**Done when:** a table with one row per node and every field above is filled.

### Step 7. Put the nodes in the infra inventory

**Where:** repo `CCI-MOC/oac-infra`, file `infra/inventory/00hosts.yaml`. This
is a PR; it can be the same PR as step 8.

**Do:** add a group for the hub under the right parent, with its controllers
and its computes. Copy a sibling's shape (for example `se_prod_hub`):

```yaml
        <hub with underscores>:
          vars:
            cluster: <hub>
            bm_management: bmc          # the file's default is openstack, which these nodes are not
            bmc_type: idrac             # the control-plane nodes' BMC type
          children:
            <hub with underscores>_controller:
              vars:
                boot_image_url: "<the boot server URL>/<hub>-agent.x86_64.iso"   # the real URL, not a variable
              hosts:
                <hub>-control-0:
                  node_name: <NODE NAME, upper case>
                  bmc_addr: <bmc address>
                # ... -control-1, -control-2
            <hub with underscores>_compute:
              vars:
                bmc_type: lenovo                # if the workers are Lenovo, as in se-prod-hub
                virtual_media_method: redfish   # as se-prod-hub's Lenovo group has
                boot_image_url: "<the same URL>"
              hosts:
                <hub>-compute-0:
                  node_name: <NODE NAME, upper case>
                  bmc_addr: <bmc address>
                # ... one entry per worker
```

**Remove any commented block elsewhere in the file that claims the
same BMCs**, so no node is claimed twice. Control-plane and worker groups may
have different BMC passwords: keep them in separate groups, because the boot
playbook stops at the first error across everything it runs (step 12).

The BMC user is `root` and the password is read from the environment variable
`BMC_PASSWORD` when the playbook runs. Which parent group a new hub goes under
(`compliant_clusters` for `se-prod-hub` and `se-core`, `nist_clusters` for
`compliant-dev-infra`) sets no variables; `check-node-lists.py` matches on the
`cluster:` value only. `virtual_media_method: redfish` is what `se-prod-hub`'s
Lenovo group sets; `compliant-dev-infra`'s Lenovo group leaves it unset, so it
uses the default (`rdmount`). Use `redfish` unless a sibling of your hardware
does not. For iDRAC groups the playbook reaches each BMC over ssh as an
inventory host, so `sshpass` and a route to the BMCs are needed. Not checked.

**Done when:** the PR is open and its checks pass.

### Step 8. Write the hub's install variables

**Where:** repo `CCI-MOC/oac-infra`, in the same PR as step 7, or its own.

**Do 8a:** add the hub to `hub-images/inventory.yml`, copying a neighbour:

```yaml
    <hub>:
      hosts:
        <hub>:
          ansible_connection: local
```

**Do 8b:** create `hub-images/group_vars/<hub>/secrets.yaml`, tracked and
identical in shape to a sibling's (copy `se-prod-hub`'s and change the name in
the path). It holds only `pull_secret:`, a lookup of
`credentials/<hub>/pull-secret.json`, which `build.sh` writes at run time from
Secrets Manager. Without this file the playbook fails on an undefined
`pull_secret`.

**Do 8c:** create `hub-images/group_vars/<hub>/vars.yml`. Start from
`hub-images/group_vars/examples/vars.yaml.example` and from a sibling that is
built the same way (`se-prod-hub` for R440 masters and SD530 workers). Fill in:

```yaml
cluster_domain_name: <name>                 # <hub domain> is this plus base_domain; se-prod-hub uses `hub`, compliant-dev-infra uses its full name
base_domain: <base domain>
master1_hostname: "<node 1 hostname>"
master1_ip: "<its address on the cluster network>"
master1_mac: "<its cluster-port MAC>"
master1_install_drive_serial: "<install disk serial>"
master1_etcd_drive_wwn: "<etcd disk WWN, quoted>"
# ... master2_*, master3_*
workers:
  - hostname: "<worker hostname>"
    ip: "<address>"
    mac: "<MAC>"
    install_drive_serial: "<serial>"
    lvms_drive_wwn: "<WWN, quoted>"
  # ... one per worker
machine_network: <cidr>
rendezvous_ip: <one of the control-plane addresses>
gateway_ip: <gateway>
dns_ip: <dns>
cluster_network: <pod cidr>
svc_network: <service cidr>
ntp: <ntp server>
api_ip: <on the cluster network>
ingress_ip: <on the cluster network>
fips_enabled: true
usbguard_enable: true                       # USBGuard in the install manifests (step 14)
etcd_disk_id_prefix: nvme                   # only if the etcd disks are NVMe (se-prod-hub's R440s); leave it out for SATA or SAS disks, which use their WWN (compliant-dev-infra)
diskencryption_mode: tang                   # never tpmv2: with no working TPM it installs unencrypted
tang_servers:
  - url: "<tang url>"
    thumbprint: "<thumbprint>"
ssh_public_key: >-
  {{ lookup("ansible.builtin.file", [playbook_dir, "credentials", "<hub>", "<hub>-key.pub"]|join("/")) }}
```

Rules that cost time before:

- **Quote every WWN.** Unquoted, `0x500a...` is read as a number and rendered
  back in decimal.
- **The Tang thumbprint comes from the server itself** (`tang-show-keys`), not
  from its `/adv` page. Several `url` entries are not several servers: one
  name and one address is one server, threshold 1, and a single point of
  failure for every disk unlock (MOC-issues #810).
- `ssh_public_key` must be ECDSA or RSA. FIPS rejects Ed25519. The
  `credentials/<hub>/<hub>-key.pub` it points at exists only inside the build
  container, which `build.sh` fills from Secrets Manager (step 9).
- `api_ip` and `ingress_ip` are on the cluster subnet.
- `usbguard_enable: true` ships USBGuard in the install manifests. That is
  built but **not yet proven on a real build**; if a node does not have it
  afterwards, step 14 says what to do.

**Do 8d:** in `docs/hardware-and-network-configuration.md`, add the hub's
rows to the per-model node tables (`### R440s`, `### SD530s`). The columns are
`Node Name | Resource Class | IPMI Address | Networking | Purpose`; Resource
Class is `r440` or `sd530` and Networking is `NIC1: <vlan>, NIC2: <vlan>`. Also
add the hub's two networks to the "OAC Networks" table at the top: its cluster
VLAN and CIDR, and a `PureStorage <hub>` row with its VLAN and CIDR.

**Done when:** the PR is open and its checks pass, and
`~/oat/oac-infra/compliance/tools/check-node-lists.py` is not yet applicable
(it needs the hub's `portworx.yaml` from step 17). Get the PR approved and
merged: step 11 builds from `main`.

### Step 9. Make the hub's SSH key and check the pull secret

**Where:** AWS Secrets Manager, with an account that can write the hub's
secrets.

**Do:** make an ECDSA or RSA keypair and store it as `cluster/<hub>/sshkey`, a
JSON secret with `publicKey` and `privateKey`:

```
ssh-keygen -t ecdsa -b 256 -N '' -f <a private temp path>/<hub>-key
```

`build.sh` fetches the public key and the pull secret from Secrets Manager
under your own session for the run, so nothing goes in the repo. Shred the
private key file once the secret is stored. Confirm
`hub-images/pull-secret` exists in Secrets Manager and that its account has
the ACM and ACS entitlements, not only OpenShift's: a pull secret without them
installs fine and fails later, one image at a time, as "denied: Token rejected
by upstream registry".

**Done when:** `cluster/<hub>/sshkey` and `hub-images/pull-secret` both exist
(`aws --profile $SM secretsmanager describe-secret --secret-id <name>`; never
`get-secret-value` into a terminal). **Not checked:** the exact commands to
store the JSON secret; use what a sibling's secret looks like as the guide.

### Step 10. Check the DNS records

**Where:** a machine on the VPN.

**Do:**

```
dig +short api.<hub domain>
dig +short api-int.<hub domain>
dig +short test.apps.<hub domain>
```

**Done when:** the first two return `api_ip` and the third returns `ingress_ip`
from step 8. If not, step 2c is not done. The build does not need them, but the
install does.

## Part 3. Build the boot media, install

### Step 11. Build the boot media on the FIPS build host

**Where:** the FIPS build host (`$BUILD_HOST`), as your own account, with agent
forwarding.

**Do:**

```
ssh -A <you>@$BUILD_HOST
cd <the oac-infra checkout>/hub-images     # its location on the build host is not documented
git pull
aws sso login --use-device-code --profile <profile>
```

**First, a dry run that changes nothing:**

```
NO_STORE=1 NO_UPLOAD=1 AWS_PROFILE=<profile> ./build.sh <hub>
```

Then the real run:

```
AWS_PROFILE=<profile> ./build.sh <hub>
```

**`-A` matters.** The last step copies the ISO to the boot server as you.
Without a forwarded agent the build runs all the way, stores the kubeconfig,
and then fails on the upload, which looks like a build failure. You also need
to be in `wheel` on the boot server. **The real run replaces
`cluster/<hub>/kubeadmin`** in Secrets Manager and the ISO on the boot server,
so on a hub that is already running, do not do it. An ISO built with
`NO_STORE=1` has credentials nobody kept: never install from it.

**Done when:** it prints `ISO generated successfully`, then the copy line, and
`<hub>-agent.x86_64.iso` is in `/srv/boot` on the boot server.

### Step 12. Boot all six nodes from it

**Where:** your shell with the oac-infra checkout, and the boot server's URL.

**Do:** `boot_image_url` in `00hosts.yaml` (step 7) must be the ISO from step
11. Each BMC password group needs its own run, because the playbook stops at
the first error:

```
cd $OAT/oac-infra/infra       # its ansible.cfg points at ./inventory
BMC_PASSWORD='<the password for this group>' \
  ansible-playbook boot-image.yaml -l <hub with underscores>_controller
BMC_PASSWORD='<...>' \
  ansible-playbook boot-image.yaml -l <hub with underscores>_compute
```

**Always `-l <group>`.** oac-apps's `docs/hardware-inventory-and-configuration.md`
runs it that way, and the playbook runs on every host it is given. Set the password without echoing it, from your password file, and never put it
in a file or a ticket: `read -rs BMC_PASSWORD; export BMC_PASSWORD`, then run
the playbook without the `BMC_PASSWORD=` prefix shown here. The playbook
powers each node off, mounts the ISO as virtual media, and sets a one-time
boot from it.

On a BMC that refuses the boot server's URL, mount the ISO through the BMC's
web console instead.

**Done when:** all six nodes show the installer on their consoles.

### Step 13. Wait for the install

**Where:** the FIPS build host, where `output/<hub>/work` lives: `build.sh`
copies only the ISO off it. To run `wait-for` from a laptop instead (plain
`openshift-install` of the same version works, as it does not need FIPS), copy
the work directory there first; it contains the kubeconfig, so treat it as a
secret.

**Do:**

```
openshift-install agent wait-for install-complete --dir output/<hub>/work
```

**Done when:** it prints `Install complete!`, in about an hour. If a node
stalls at the disk unlock prompt, the runbook's section 9 (disk unlock rows)
covers the causes, most often no route to Tang or a gateway on the storage VLAN.

The build host has no `openshift-install` of its own (checked 2026-12-18), so run
it from the builder image, which has `openshift-install-fips` (its `version`
runs there; `wait-for` itself not yet tried):

```
podman run --rm -v <the oac-infra checkout>:/work:z hub-image-builder:<release> \
  openshift-install-fips agent wait-for install-complete --dir /work/hub-images/output/<hub>/work
```

### Step 14. Fetch the kubeconfig and run the first checks

**Where:** your shell.

**Do:**

```
(umask 077; aws --profile $SM secretsmanager get-secret-value --secret-id cluster/<hub>/kubeadmin \
  --query SecretBinary --output text | base64 -d > $HUB)
export KUBECONFIG=$HUB
oc get nodes                               # six Ready: three control-plane, three workers
cd $OAT/oac-apps && bootstrap/verify-compliance-hub.sh
```

`verify-compliance-hub.sh` is read-only (apart from a debug pod per node). It
checks that every node has FIPS on and that root, etcd and LVM disks are LUKS2
with one Tang-bound keyslot.

Then check USBGuard, which `usbguard_enable: true` should have put in the
install:

```
oc get mc | grep -i usbguard
```

**Done when:** `verify-compliance-hub.sh` exits 0 and the six nodes are Ready.
If a check fails, reinstall; do not patch around it. If USBGuard is missing
(this is the unproven part), apply it as the runbook's section 4.4 says: pause
the master pool, apply `usbguard-enable-machineconfig.yaml` from oac-apps
`bootstrap/machineconfigs/` (and `usbguard-enable-worker-machineconfig.yaml`
for the workers), wait for a new rendered config, unpause. **Do not apply
`nr-cpus-machineconfig.yaml`**, which is in the same directory (runbook 4.4). Do it
now, while the hub is empty and each reboot is cheap.

## Part 4. Identity, Argo and storage

### Step 15. Set the service account issuer and upload the OIDC keys

**Where:** your shell. Before anything on the hub needs AWS. This restarts the
API servers and most pods, which is harmless on an empty hub.

**Do:**

```
aws sso login --profile $CO
cd $OAT/oac-apps
KUBECONFIG=$HUB AWS_PROFILE=$CO CLUSTER_NAME=<hub> bootstrap/setup-oidc.sh -f
```

`-f` replaces keys that a previous cluster of the same name left in the
bucket; without it AWS rejects every token after a rebuild. It asks "Do you
want to update it now? (y/N)" before it sets the issuer: answer `y`. If an
upload fails with "Token has expired and refresh failed" right after login,
run `aws sso logout` and log in again.

**Done when:**

```
oc get authentication cluster -o jsonpath='{.spec.serviceAccountIssuer}{"\n"}'
curl -s https://oac-clusters-oidc.s3.us-east-1.amazonaws.com/<hub>/.well-known/openid-configuration | jq .issuer
oc get co kube-apiserver     # Available, not Progressing (about 20 minutes)
```

The two issuers match and `kube-apiserver` has settled.

### Step 16. Merge the AWS PR

**Where:** the moc-aws PR from step 4.

**Do:** now merge it, and have the maintainers apply it.

**Done when:** the apply succeeds. If it fails with "Please check
.well-known/openid-configuration", step 15 is not complete; run the apply
again once it is.

### Step 17. The hub's values in oac-apps, and the compliance marker

**Where:** repo `CCI-MOC/oac-apps`, one PR. Copy the files from a sibling hub
(`se-prod-hub` or `compliant-dev-infra`) and change what the hub's name,
networks and namespaces change. The commit message rules are in
[STEPS-HUB-WORKER.md](STEPS-HUB-WORKER.md) step 6.

**Read this first: the marker turns on the compliance components, and one of
them reboots every node.** `nfs-tls` and `platform-hardening`, which this step
and step 19 need, are generated only for a hub that has
`hosted-clusters/<hub>/compliance.yaml` (the "marker": a comment-only file,
copy `hosted-clusters/se-prod-hub/compliance.yaml`). The same marker turns on
the compliance operator, file integrity, the audit and etcd-backup charts, ACS
and node hardening (about 380 MachineConfigs, every node rebooting once, about
10 minutes each). So **pause both machine config pools before this PR merges**,
and leave them paused until the next document says to unpause them:

```
export KUBECONFIG=$HUB
oc patch mcp master --type merge -p '{"spec":{"paused":true}}'
oc patch mcp worker --type merge -p '{"spec":{"paused":true}}'
```

Not checked: the runbook puts the hub values (4.6) and the compliance PR (4.10)
in separate steps, and 4.8's storage check before the marker. That order looks
older than the marker. This document puts the marker here because the storage
check cannot pass without it.

**Do 17a:** create these under `values/<hub>/local-cluster/`:

| File | What |
|---|---|
| `external-secrets.yaml` | the `eso-<hub>` role |
| `portworx.yaml` | `externalSecret` (`secretStore: aws-secrets-manager`, `remoteKey: cluster/<hub>/portworx`); `subscription.installPlanApproval: Manual` (so an upgrade is approved by hand); the `nodes:` (`name`, `interface`: the storage NIC's name, read from a sibling of the same model and slot, then checked in step 19); `network` (the storage CIDR, `range.start` and `range.end`, and the `routes` to the FlashBlade management address via the storage VLAN's gateway); `tls: true` |
| `nfs-tls.yaml` | `tlshd` on every node: `image.repository: ghcr.io/cci-moc/tlshd` with a pinned `digest`, the CA from `cluster/<hub>/nfs-tls-ca`, `storageClass.enabled: false` |
| `cert-manager.yaml`, `external-dns-operator.yaml` | the `cert-manager-<hub>` role, the zone, and the external-dns IAM user's secret (step 2) |
| `openshift-gitops.yaml` | the Argo controller at 8Gi, or it runs out of memory once clusters arrive |
| `acm.yaml`, `acm-placements.yaml`, `hcp-config.yaml`, `metallb.yaml` | ACM and the agent install service (including its `sshAuthorizedKey`); the hosted-clusters ingress address and `hcp` domain; the MetalLB pool |
| `cluster-certificates.yaml` | a Let's Encrypt wildcard for the apps routes; the API certificate stays off |
| `keycloak-oauth.yaml` | hub login through the step 2j client, reading `cluster/<hub>/keycloak-oidc`. Its Application is `apps/<hub>/keycloak-oauth.yaml` at the **repo root**, not under `values/` |
| `lvmcluster.yaml` | the LVMCluster device selector at `/dev/mapper/lvms` |
| `platform-hardening.yaml` | etcd encryption (`apiServerEncryption: enabled: true, type: aesgcm`), the audit profile, allowed registries |
| `cluster-version.yaml`, `acm-observability.yaml`, `cluster-observability-operator.yaml`, `object-storage-proxy.yaml`, `user-workload-monitoring.yaml` | the other non-compliance hub components a real hub has: copy a sibling's and change the names, addresses and sizes. Not checked: which of these a first build can leave out |

**Do 17b:** create `hosted-clusters/<hub>/values.yaml` (defaults for the
clusters this hub hosts: `baseDomain`, `managementCluster`, `hcpInternalDomain`,
the root-disk Tang list, `imageConfig`; copy a sibling's) and the marker
`hosted-clusters/<hub>/compliance.yaml`.

**Do 17c:** the compliance components read their own values files under
`values/<hub>/local-cluster/`: `compliance-operator`, `compliance-node-hardening`,
`audit-logging`, `etcd-backup`, `file-integrity`, `rhacs`,
`namespace-guardrails-app`. Copy a sibling's, **but empty the lists that name the
sibling's hosted clusters** (`etcd-backup.yaml` `hostedClusters`, and
`audit-logging.yaml` `logAlerts.ruleNamespaces` and `auditWriters.clusters`),
or those apps will not sync. The next document says what else to change in each.

**Set the storage values so that storage is TLS-only from the first volume:**
`portworx.yaml` and `nfs-tls.yaml` go in the same PR. Set etcd encryption
**now**, while etcd is empty; re-encrypting a busy hub stalled one hub's
masters before.

Then check the three node lists agree:

```
$OAT/oac-infra/compliance/tools/check-node-lists.py <hub> --infra $OAT/oac-infra --apps $OAT/oac-apps
```

**Done when:** the PR is merged and `check-node-lists.py` reports no
disagreement.

### Step 18. Bootstrap Argo CD

**Where:** your shell, in the oac-apps checkout, on the hub.

**Do:**

```
cd $OAT/oac-apps
KUBECONFIG=$HUB bootstrap/setup-gitops.sh
helm template bootstrap ./bootstrap --set hubName=<hub> | KUBECONFIG=$HUB oc apply -f -
KUBECONFIG=$HUB oc -n openshift-gitops get applications.argoproj.io
```

The first installs the OpenShift GitOps operator and its Argo CD instance
(about 5 minutes); the second needs its custom resources. Use
`applications.argoproj.io`: ACM adds another `Application` type, and plain
`oc get applications` lists that one, empty.

**Done when:** every application is Synced and Healthy, after about 30
minutes. **Expect `hub-portworx` to stay Degraded** until step 19 passes: Argo
does not retry a failed commit, so re-sync it by hand then. To see why an app
is Degraded:
`oc -n openshift-gitops get applications.argoproj.io <app> -o jsonpath='{.status.conditions}'`.

### Step 19. Check storage is TLS-only, before any volume

**Where:** your shell.

**Do:**

```
cd $OAT/oac-infra/compliance
KUBECONFIG=$HUB AWS_PROFILE=$SM tests/hub-preflight.sh <hub>
KUBECONFIG=$HUB oc get sc
KUBECONFIG=$HUB oc -n nfs-tls get pods
```

**Expect the first run to fail** `hub-portworx` and `pure-fb-nfsv4`: the
preflight requires `hub-portworx` and `hub-external-secrets` to be Synced and
Healthy, and step 18 left `hub-portworx` Degraded by design. Re-sync it, then
run the preflight again.

**Done when:** every check passes; `pure-fb-nfsv4` is the default class; and
`tlshd` is Running on every node. If `pure-fb-nfsv4` is missing, re-sync
`hub-portworx` (Argo does not retry). **`tlshd` must be running first**:
volumes that have waited since the install (Prometheus, assisted-service)
bind the moment the class exists, and without `tlshd` every pending mount
fails with `mount.nfs: No such process`.

Then check each worker's storage bridge (the same check 4 as step 12 of
STEPS-HUB-WORKER.md): `oc get nns <node>` shows `br-storage` with the uplink
as a port and an address, and the `interface` in `portworx.yaml` is the name
`oc get nns` shows holding an address in the storage subnet. If it is
different, fix `portworx.yaml` by PR.

## What you have now

The next document is STEPS-HUB-COMPLIANCE.md (`oac-apps/compliance/docs/STEPS-HUB-COMPLIANCE.md`).

A hub that is installed, encrypted against Tang, reachable, running Argo CD
and serving storage over TLS. Not yet done, and the next document's job: the
compliance values and marker, node hardening (which reboots every node),
AIDE, ACS, the etcd backup record, and the scans.

## Parts of this still by hand, and why

- **Steps 1, 3, 7, 8, 17** are decisions and text in files. There is no tool
  that knows your hardware.
- **Step 2** is other teams' work.
- **Steps 9 and 12** need secrets and BMC passwords typed by a person.
- **Step 5's record** has no agreed home.
