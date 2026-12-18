# Compliant hub and cluster runbook: build, operate, rebuild

*The procedure. Built from the run of 2026-11-18 to 24 (compliant-dev-infra,
compliant-dev-workload0 and andalusia), and extended since with the
rebuild of andalusia on 2026-12-15, the failures met, break-glass and day
two. Open items are marked **TODO**.*

This is the single procedure for standing up a compliant (FIPS, NIST
800-171, HIPAA) OAC hub and the clusters it carries, including the
long-lived pieces a rebuild keeps: DNS zones, the FlashBlade realm, AWS
roles, the Keycloak client and the oac-apps values. It also covers what
happens after the build: rebuilding a hosted cluster under its own name
(6.7), the known failures (9), break-glass access (11) and replacing a
worker (13). The file was called `NEW-HUB-RUNBOOK.md` until 2026-12-15;
that name is kept as a link to this one, so old references still work.

Compliance itself is no longer a procedure. Since 2026-11-24 every
compliance component is on CCI-MOC/oac-apps main, switched on by one
marker file per hub (4.10). The steps below are about everything else.

Related:

- [BUILD.md](BUILD.md): why each step is there, and the general rules.

## What the cluster roles are called

Red Hat's nomenclature, which the team agreed to adopt on
[MOC-issues #801](https://github.com/CCI-MOC/MOC-issues/issues/801)
(2026-11-30), against what these files and the oac-apps charts actually
say. The collision worth knowing is that **on the clusters that exist
today, `-infra` means the hub, not an infrastructure cluster.**

| Role | Red Hat's term | Here | Example |
|---|---|---|---|
| Runs ACM and HyperShift; carries the others | hub cluster | the **hub**. Existing ones are named `*-infra`; new ones are `*-hub` | `compliant-dev-infra`, and `*-hub` from here on |
| Its nodes run another cluster's worker VMs | infrastructure cluster | the **hypervisor**, and so do the chart keys `hypervisorClusters` and `hypervisor-cluster.yaml` | `compliant-dev-workload0` |
| A hosted cluster of the hub, bare metal or VM workers | workload cluster | **workload cluster** or **hosted cluster** | `compliant-dev-workload0`, `andalusia` |

Two things that follow:

- **`-infra` is the hub, on the clusters that have it.** oac-apps'
  `infra-cluster-deployment.md` means the hub, not an infrastructure
  cluster in Red Hat's sense. New hubs are named `*-hub` instead
  (#801, 2026-11-30), so this collision is a fact about the
  existing names rather than a rule to keep following. `compliant-dev-infra`
  is a hub despite its name; nothing built from now on will be.
- **The roles are not exclusive.** `compliant-dev-workload0` is a workload
  cluster of the hub *and* the infrastructure cluster for `andalusia`.

These files keep saying **hypervisor** rather than "infrastructure
cluster", because the oac-apps values a reader has to type are
`hypervisorClusters` and `hypervisor-cluster.yaml`. Prose that disagreed
with the keys would be worse than prose that disagrees with the team's
term, so this table is the map between them.

Names below: `<hub>`, `<cluster>`, and `<zone>` for the hub's internal DNS
zone (compliant-dev-infra: `nist.int.massopen.cloud`). Times are UTC.

---

## 0. Before you start

**Access you need:**

| For | Access |
|---|---|
| The kubeadmin kubeconfig, ACS secrets, the preflight | AWS SSO, `SecretsManagerOperatorAccess` permission set |
| Uploading OIDC signing keys (4.5, 6.4) | AWS SSO, `ClusterOperatorAccess` (membership in `moc-aws-cluster-operators`) |
| The nodes | The MOC VPN, with the hub's subnet in your WireGuard `AllowedIPs`, and the BMCs, in case a node does not come back |
| The install | CCI-MOC/oac-infra `hub-images`: a pull secret and SSH key in Secrets Manager. The pull secret's account needs ACM and ACS entitlements, not only OpenShift's (4.11) |
| PRs | Write to forks of CCI-MOC/oac-apps; reviewers by topic in §10 |

**Tools:** `oc`, `helm`, `aws`, `jq`, `gh`, `ansible` with
`ansible.utils`. Building boot media needs none of them locally: the FIPS
build host does it (4.2).

**Checkouts:**

```
git clone https://github.com/CCI-MOC/oac-apps.git ~/oat/oac-apps
git clone https://github.com/CCI-MOC/oac-infra.git ~/oat/oac-infra
```

**Shell setup**, for every session (the profile names end in the MOC AWS
account number, shown here as `<account>`):

```
export SM=SecretsManagerOperatorAccess-<account>
export CO=ClusterOperatorAccess-<account>
export HUB=$HOME/kubeadmin-<hub>
aws sso login --profile $SM
```

**Health check before any change that restarts something on the hub:**

```
KUBECONFIG=$HUB oc get nodes                                   # all Ready
KUBECONFIG=$HUB oc -n openshift-etcd get pods -l app=etcd      # 3 Running, 5/5
```

If a node is NotReady, wait. On compliant-dev-infra's FC830 predecessors,
spells lasted from a minute to three hours; etcd kept quorum in all of
them.

---

## 1. Decide first

These block the build (BUILD.md, "Before either"):

- **The cluster's name**, and name it `*-hub`, not `*-infra` (MOC-issues #801,
  2026-11-30). Decide it here because it is not a label,
  it is an identifier baked into things built by other people: the
  Secrets Manager paths under `cluster/<hub>/` (`kubeadmin`, `sshkey`,
  `portworx`, `nfs-tls-ca`, `keycloak-oidc`, `etcd-backup-volume`, `aws-oidc`,
  `hostedcluster/`, `pure-cosi` and more), `values/<hub>`,
  `hosted-clusters/<hub>`, `group_vars/<hub>`, `/srv/boot/<hub>` on the
  bastion, a FlashBlade realm named after the cluster, and the DNS zones.
  Renaming later means touching all of it, across three teams.
- Which workloads hold CUI or ePHI, and so whether this hub is needed (P4).
- The system-use notice text (P5).
- The registry allowlist (P6).
- An audit and alert destination, or keep audit on the hub's Loki for
  now (P9).
- Hardware: see 4.1. The wrong shape costs weeks.
- Which Tang server the nodes unlock against, and whether it will still
  be there in a year (MOC-issues #810). Every node needs it at every
  boot. Not TPM: see 4.2.

---

## 2. Day one: request in parallel

Open one tracking issue that links every PR below. Each has a different
owner, and most take days. Ask a named reviewer on each.

| # | What | Repo | Owner | Example | Done when |
|---|---|---|---|---|---|
| 2.1 | The hub's DNS zone in Route 53 | `moc-aws` | moc-aws maintainers | [#54](https://github.com/CCI-MOC/moc-aws/pull/54) | The zone exists |
| 2.2 | Delegate `<zone>` to it from internal DNS | `moc-dns` | DNS admins | [#33](https://github.com/CCI-MOC/moc-dns/pull/33) | `dig NS <zone>` answers with Route 53 |
| 2.3 | Hub records: `api`, `api-int`, `*.apps` | `moc-aws` (in the zone) | moc-aws maintainers | [#77](https://github.com/CCI-MOC/moc-aws/pull/77) | They resolve on the VPN |
| 2.4 | A FlashBlade realm per cluster, named after it | `everpure-moc` `realms.yaml` | FlashBlade admins | [#38](https://github.com/CCI-MOC/everpure-moc/pull/38) | Merged |
| 2.5 | Run the realm playbook | `everpure-moc` | FlashBlade admins | (by hand) | `cluster/<hub>/portworx` in Secrets Manager |
| 2.6 | A realm certificate **marked as a CA** | on the FlashBlade | FlashBlade admins and hub owner | (by hand) | `<realm>::realm-cert` imported; the `.crt` in `cluster/<hub>/nfs-tls-ca` |
| 2.7 | Membership in `moc-aws-cluster-operators` for the hub owner | `moc-aws` `sso-users.tf` | moc-aws maintainers | [#60](https://github.com/CCI-MOC/moc-aws/pull/60) | `ClusterOperatorAccess` profile logs in |
| 2.8 | Cluster and storage VLANs on each node's ports, storage untagged, **no default route on the storage VLAN's DHCP** | switches | network admins | ansible-switches [#148](https://github.com/CCI-MOC/ansible-switches/pull/148) | DHCP leases on both; one default route, via the cluster network |
| 2.9 | Nodes on the management network, VPN only, inventory entries | `oac-infra` | infra admins | [#32](https://github.com/CCI-MOC/oac-infra/pull/32) | Nodes PXE or ISO boot |
| 2.10 | A Keycloak client for the hub, redirect `https://oauth-openshift.apps.<hub domain>/oauth2callback/mocsso` | `moc-keycloak` `main.tf` | Keycloak maintainers | [#68](https://github.com/CCI-MOC/moc-keycloak/pull/68) | Secret in `cluster/<hub>/keycloak-oidc` |

The realm playbook gives a realm the FlashBlade's own self-signed
certificate, which is `CA:FALSE`. Storage over TLS needs a CA-marked one
(2.6): generate it with BUILD.md I8's `openssl` command, with the key
made where it is imported, and import it through the FlashBlade API with
an admin token. Without it every S3 request returns 503 and NFS mounts
refuse the handshake.

---

## 3. Before install: the AWS identity, in two halves

The hub's external-secrets and cert-manager authenticate to AWS through
the hub's OIDC issuer. AWS checks the issuer's documents when the
provider is created, so the order is fixed:

1. Open the moc-aws PR now: an `openshift_oidc_clusters` entry and
   `eso-<hub>`, `cert-manager-<hub>` roles, with cert-manager allowed in
   `<zone>`. **Do not merge yet.**
2. After install (4.5), upload the hub's OIDC documents.
3. Then merge and apply. Merging first fails with "Please check
   .well-known/openid-configuration", and the apply has to be re-run.

The issuer URL contains the cluster's name, so a renamed or rebuilt hub
needs new entries; it cannot reuse the old ones.

---

## 4. The hub

Upstream: oac-apps `docs/hub-cluster-deployment.md`. Why each step:
[BUILD.md](BUILD.md) Part 1.

### 4.1 Layout and hardware

**Three dedicated control-plane nodes and three workers, installed
together,** as oac-prod-infra has. Not compact: a compliant hub is on its
way to production, and compact under FIPS is the one combination that
failed. nist-dev-infra's three compact FC830s (176 threads each) crashed
etcd under FIPS TLS load, while oac-dev-infra runs compact on the same
hardware without FIPS.

- **Control-plane nodes: prefer recent, one- or two-socket hardware.** This
  used to say "about 40 cores" and to cap anything larger. It no longer does,
  and core count is **not** grounds to reject a node: see MOC-issues #870 and
  BUILD.md step 5. The failure behind that advice was real but its cause was
  not established -- those masters were 4-socket Broadwell FC830s, so sockets,
  cross-socket lock traffic and CPU generation all moved with the core count,
  and USBGuard was enabled in the same reboot as the cap. `nr_cpus=40` is kept
  as something to try **if** a control plane starts going NotReady with etcd
  thread pile-ups (4.4), not as a precaution. compliant-dev-infra's 48-CPU
  R440s run uncapped and steady.
- **Nodes new, or wiped since their last use** (800-171 3.8.3), every
  disk, **with the record kept**. The procedure and what to save are in
  6.2; it applies to a hub's own nodes just as much as to a workload
  cluster's.
- **A second disk on each master** for etcd, and **on each worker** for
  LVM Storage (the hosted clusters' etcd, 4.13).
- **Secure Boot off.** Dell R440s with it on would not boot the agent
  ISO, and one refused a PCIe SSD's option ROM at POST
  (`UEFI0072`). Nothing in the scans or in ACS requires Secure Boot.
- **Check the boot mode.** An FC430 sled in UEFI mode with no hard disk
  in its boot order dropped its discovery ISO to GRUB; in legacy BIOS
  mode it installed. If a sled will not power on from its BMC, reset the
  iDRAC first (`racadm racreset`).
- **Name disks by serial or WWN, never `sdX`:** the names change between
  boots. On compliant-dev-infra's workers the install disk was `sda` in
  discovery and `sdb` once installed.
- **BMC passwords differ between hardware types.** The boot playbook has
  `any_errors_fatal`, so boot each group in its own run.

**Networks.** Every node gets DHCP on both ports: the cluster network on
port 1, the storage VLAN untagged on port 2. **The storage VLAN must not
hand out a gateway.** When it did, its default route sometimes won in
early boot, the node could not reach Tang, and it stayed at the disk
unlock prompt.

**Node details.** Boot each node from the bastion's discovery ISO
(`http://10.2.0.82/boot/discovery.iso`, or `discovery-r440.iso` for
R440s, which the generic one does not boot) and read
`http://<node-ip-on-cluster-network>/index.txt`. Record each node's MAC
on the cluster network, the install disk's serial, the second disk's WWN,
and the thread count.

**Inventory.** Add a group for the hub under the right parent in
oac-infra `infra/inventory/00hosts.yaml`, with controllers and computes,
their `node_name`, `bmc_addr` and the `boot_image_url` each needs. Remove
any commented block that claims the same BMCs, so no node is claimed
twice.

### 4.2 Install vars and boot media

**oac-infra `hub-images/group_vars/<hub>/vars.yml`, in one PR,** with an
entry for `<hub>` in `hub-images/inventory.yml`:

- `master1` to `master3`: hostnames, IPs, MACs, `install_drive_serial`
  and `etcd_drive_wwn` from 4.1. **Quote the WWNs:** YAML reads an
  unquoted `0x...` as a number, and Jinja writes it back in decimal.
- A `workers:` list: hostname, ip, mac, `install_drive_serial`, and
  `lvms_drive_wwn` for the LVM Storage disk. See
  `group_vars/examples/vars.yaml.example`.
- `diskencryption_mode: tang`, with `tang_servers` (url, thumbprint).
  Take the thumbprint from the server itself (`tang-show-keys`), not from
  its `/adv`. Every node's root disk, the masters' etcd disks and the
  workers' LVM Storage disks are then LUKS2, unlocked only through Tang.
  **Not `tpmv2`:** on hardware with no working TPM it installs
  unencrypted without saying so.
  **Several urls are not several servers.** `clevis luks list` prints one
  `sss` line however many Tang urls it holds, so two entries look like
  redundancy whether or not they are. compliant-dev-infra has two,
  `tang.massopen.cloud` and `172.16.1.1`, and the name resolves to that
  address: one server, threshold 1. T-19 resolves each url and warns when
  they collapse to one address. Give prod distinct hosts, or know that you
  have a single point of failure for every disk unlock (MOC-issues #810).
- `cluster_domain_name: <hub>`, `base_domain`, the networks,
  `rendezvous_ip` (one of the control-plane IPs), `api_ip`, `ingress_ip`,
  `fips_enabled: true`.
- `ssh_public_key`: ECDSA or RSA. FIPS rejects Ed25519.

**Before building:** `cluster/<hub>/sshkey` and `hub-images/pull-secret`
in Secrets Manager, and the api, api-int and `*.apps` records (2.3).

**Build the boot media on the FIPS build host.**
`openshift-install-fips` will not make media for a FIPS cluster on a host
without FIPS mode, so this runs on `fips-builder` (10.2.0.99; oac-infra
[#33](https://github.com/CCI-MOC/oac-infra/pull/33), MOC-issues #792),
which is FIPS-enabled and registered:

```
ssh -A <your account>@10.2.0.99
cd hub-images
aws sso login --use-device-code --profile <profile>   # the host stores no AWS keys
AWS_PROFILE=<profile> ./build.sh <hub>
```

Your own account, not `builder`: `build.sh` fetches the pull secret and
the hub's SSH key under your AWS SSO session, and `builder` is a shared
identity. Ask for an account in oac-infra `hub-images/builder/operators`
if you have none; the key there has to be ECDSA or RSA, because the FIPS
crypto policy rejects Ed25519.

**`-A` matters for the upload.** The last step rsyncs the ISO to the
bastion, authenticating outward as you, and operator accounts on the build
host hold an `authorized_keys` and no private key. Without a forwarded
agent the run finishes the playbook, stores the kubeconfig, and only then
fails on the upload -- which reads as a build failure rather than an SSH
one. You also need to be in `wheel` on the bastion, since `/srv/boot` is
group-writable by it.

Strictly it is only that step that needs the agent, so the `NO_UPLOAD=1`
dry run below works without it. For a real build there is no point: an ISO
that never reaches `/srv/boot` is an ISO nothing can boot from. Treat `-A`
as part of the command.

It fetches the SSH key and pull secret from Secrets Manager, builds the
ISO, stores the new cluster's kubeadmin kubeconfig in Secrets Manager,
and copies the ISO to the bastion's
`/srv/boot/<hub>-agent.x86_64.iso`. **Expect:** `ISO generated
successfully`, then the rsync line.

For a dry run that changes nothing, add `NO_STORE=1` (keeps a live hub's
kubeadmin secret) and `NO_UPLOAD=1` (keeps the bastion's ISO). An ISO
built with `NO_STORE=1` has credentials nobody kept: do not install from
it, build a fresh one.

### 4.3 Boot, and the first checks

Point the hub's groups in `00hosts.yaml` at
`http://10.2.0.82/boot/<hub>-agent.x86_64.iso` and boot all six
(`docs/hardware-inventory-and-configuration.md`, "Boot configuration"),
each BMC password group in its own run. Then wait. `wait-for` does not
need FIPS, so the plain `openshift-install` of the same version works
from a laptop on the VPN:

```
openshift-install agent wait-for install-complete --dir output/<hub>/work
```

**Expect:** `Install complete!` in about an hour. If a node stalls, see
§9: the disk unlock rows.

Fetch the kubeconfig the build stored, and keep it out of every repo:

```
(umask 077; aws --profile $SM secretsmanager get-secret-value --secret-id cluster/<hub>/kubeadmin \
  --query SecretBinary --output text | base64 -d > $HUB)
```

**Check FIPS on every node.** `bootstrap/verify-compliance-hub.sh` (oac-apps
#444) does the FIPS and the Tang and LUKS checks below, read-only apart from a
debug pod per node, and exits 1 on a failure. `bootstrap/setup-compliance-hub.sh`
(#412) runs this check, the Tang check below and 4.4's USBGuard in one go
(no longer the etcd patch: that is chart values now, see below); it has not been used for a build recorded here, and
its shape is changing (oac-apps #426, RUNBOOK-AUTOMATION.md). The steps are
kept by hand below. If any check fails, reinstall:

```
export KUBECONFIG=$HUB
oc get nodes                                                    # 6 Ready: 3 control-plane, 3 worker
oc get cm cluster-config-v1 -n kube-system -o yaml | grep fips  # fips: true
for n in $(oc get nodes -o name); do
  oc debug $n -q -- chroot /host cat /proc/sys/crypto/fips_enabled   # 1
done
```

**And Tang on every data disk:** `root` on all six, `etcd` on the
masters, `lvms` on the workers, each with one keyslot, a clevis token and
no passphrase:

```
for n in $(oc get nodes -o name); do
  oc debug $n -q -- chroot /host sh -c 'for m in root etcd lvms; do
    [ -e /dev/mapper/$m ] || continue
    d=$(cryptsetup status $m | awk "/device:/{print \$2}")
    echo "$(hostname) $m keyslots=$(cryptsetup luksDump $d | grep -cE "^  [0-9]+: luks2") $(clevis luks list -d $d)"
  done'
done
```

**Turn on etcd encryption now, while etcd is empty.** Re-encrypting a
busy hub stalled nist-dev-infra's masters and became a POA&M item there;
on a new hub it costs nothing. oac-apps owns the setting now (#426), and
`setup-compliance-hub.sh` no longer patches it. Set it in the hub's
platform-hardening values, before the hub carries anything:

```
apiServerEncryption:
  enabled: true
  type: aesgcm
```

Then watch it finish:

```
oc get openshiftapiserver -o=jsonpath='{range .items[0].status.conditions[?(@.type=="Encrypted")]}{.reason}{"\n"}{end}'
# EncryptionCompleted, within about 20 minutes
```

Do not change the type or turn it off on a hub in use: off decrypts etcd,
and a new type re-encrypts every resource. compliant-dev-infra and
se-prod-hub run aesgcm; se-core runs aescbc, pinned in its values, and
moving it is deferred.

### 4.4 USBGuard

**A hub built with `usbguard_enable: true` already has it, and there is
nothing to apply here.** Set the flag in the hub's
`hub-images/group_vars/<hub>/vars.yml` (STEPS-HUB-BUILD.md has it): `build.sh`
then puts `99-master-usbguard-enable.yaml` and `99-worker-usbguard-enable.yaml`
in the install manifests (oac-infra #66), so USBGuard costs no reboot. Check
after the install:

```
oc get mc | grep -i usbguard      # 99-master-usbguard-enable, 99-worker-usbguard-enable
```

The unit waits for an extension that node hardening installs later, so
`systemctl is-enabled usbguard` reports no such unit until then; that is
expected, and the workers' scan fails `service-usbguard-enabled` only if the
worker MachineConfig is missing.

**A hub built without the flag** (it is off by default) needs the same two
MachineConfigs applied afterwards. They are in oac-apps
`bootstrap/machineconfigs/`, byte-identical to the ones in the install
manifests, and `setup-compliance-hub.sh` applies them. Use one copy. Applied
after the install they cost a reboot of every node, so do it while the hub is
empty: each master reboots once, and drains are cheap with nothing running.

To apply them by hand (masters first):

```
export KUBECONFIG=$HUB
oc patch mcp master --type merge -p '{"spec":{"paused":true}}'
oc apply -f <oac-apps>/bootstrap/machineconfigs/usbguard-enable-machineconfig.yaml
oc get mc $(oc get mcp master -o jsonpath='{.spec.configuration.name}') \
  -o jsonpath='{.metadata.name}{"\n"}'      # a new rendered name, a minute or two later
oc patch mcp master --type merge -p '{"spec":{"paused":false}}'
oc wait mcp/master --for=condition=Updated --timeout=90m
```

The rendered config name changes a minute or two after `apply`. If it has not
changed yet, wait and look again before unpausing.

The masters' MachineConfig does not cover the workers, whose scan then fails
`service-usbguard-enabled`; the worker copy is
`<oac-apps>/bootstrap/machineconfigs/usbguard-enable-worker-machineconfig.yaml`
(one reboot each, about 20 minutes).

**Do not add `nr-cpus-machineconfig.yaml` (oac-apps `bootstrap/machineconfigs/`)
here.** This step used to apply it alongside USBGuard whenever the
masters had more than about 40 threads. Two reasons it does not any more. It is not justified: the cause of the failure it
was meant to prevent was never established (MOC-issues #870), the hardware it
came from is being retired (#851), and compliant-dev-infra's 48-CPU masters
run uncapped and steady. And applying both in one reboot is what made the
original evidence unreadable -- the improvement attributed to the CPU cap was
measured on a round that enabled USBGuard at the same time, so neither can be
credited.

If a control plane does start going NotReady with etcd thread pile-ups, the
MachineConfig is kept and 9.1 says to try it. Apply it on its own then, in a
reboot of its own, so the result means something.

### 4.5 The service account issuer and OIDC keys

Before anything on the hub needs AWS. The install templates cannot set
`serviceAccountIssuer`, so the script sets it; that restarts the API
servers and most pods, which is harmless on an empty hub. `-f` replaces
any keys a previous cluster of the same name left in S3; without it AWS
rejects every token.

```
aws sso login --profile $CO
cd ~/oat/oac-apps
KUBECONFIG=$HUB AWS_PROFILE=$CO CLUSTER_NAME=<hub> bootstrap/setup-oidc.sh -f
```

Answer yes when it asks to set the issuer. If an upload fails with "Token
has expired and refresh failed" right after `aws sso login`, the login
reused an expired portal session: `aws sso logout`, then log in again.

```
KUBECONFIG=$HUB oc get authentication cluster -o jsonpath='{.spec.serviceAccountIssuer}{"\n"}'
curl -s https://oac-clusters-oidc.s3.us-east-1.amazonaws.com/<hub>/.well-known/openid-configuration | jq .issuer
KUBECONFIG=$HUB oc get co kube-apiserver                     # Available, not Progressing (about 20 minutes)
```

Then merge and apply the moc-aws PR from §3.

### 4.6 The hub's values in oac-apps

One PR, in `values/<hub>/local-cluster/`:

| File | What |
|---|---|
| `external-secrets.yaml` | The `eso-<hub>` role |
| `portworx.yaml` | Nodes, storage ports and subnet, `tls: true` |
| `nfs-tls.yaml` | `tlshd` on every node, CA from `cluster/<hub>/nfs-tls-ca`, `storageClass.enabled: false` |
| `cert-manager.yaml`, `external-dns-operator.yaml` | The `cert-manager-<hub>` role, the zone |
| `openshift-gitops.yaml` | Argo controller at 8Gi, or it OOMs once clusters arrive |
| `acm.yaml`, `acm-placements.yaml`, `hcp-config.yaml`, `metallb.yaml` | ACM, the agent install service, the hosted-clusters router |
| `cluster-certificates.yaml` | A Let's Encrypt wildcard for the apps routes; the API certificate stays off, because agents and kubeconfigs trust the cluster's own CA |
| `keycloak-oauth.yaml`, and `apps/<hub>/keycloak-oauth.yaml` | Hub SSO through the 2.10 client, with `tokenConfig` (86400 s, 10m0s) |
| `lvmcluster.yaml` | The LVMCluster device selector at `/dev/mapper/lvms` (4.13) |
| `platform-hardening.yaml` | `apiServerEncryption` (`enabled: true`, `type: aesgcm`; set before the hub carries anything, 4.3), the audit profile, allowed registries |

**Storage is TLS only from the first volume:** `portworx.yaml` and
`nfs-tls.yaml` go in together, or `nfs-tls` first (BUILD.md, "Storage is
TLS-only from its first volume").

The compliance values are a separate list, in 4.10.

### 4.7 Bootstrap Argo

Install the OpenShift GitOps operator and its ArgoCD instance first
(about 5 minutes); the bootstrap Application needs its CRDs.

```
cd ~/oat/oac-apps
KUBECONFIG=$HUB bootstrap/setup-gitops.sh
helm template bootstrap ./bootstrap --set hubName=<hub> | KUBECONFIG=$HUB oc apply -f -
KUBECONFIG=$HUB oc -n openshift-gitops get applications.argoproj.io      # all Synced, Healthy, after about 30 minutes
```

Use `applications.argoproj.io`: ACM adds another `Application` type, and
plain `oc get applications` lists that one, empty.

**If an app stays Degraded,** read its message
(`oc -n openshift-gitops get applications.argoproj.io <app> -o jsonpath='{.status.conditions}'`).
`hub-portworx` fails until 4.8 passes; re-sync it by hand then, because
Argo does not retry a failed commit.

### 4.8 Storage, TLS only, before any volume

```
cd ~/oat/oac-infra/compliance
KUBECONFIG=$HUB AWS_PROFILE=$SM tests/hub-preflight.sh <hub>   # every check PASS
KUBECONFIG=$HUB oc get sc                  # pure-fb-nfsv4 (default), TLS
KUBECONFIG=$HUB oc -n nfs-tls get pods     # tlshd Running on every node
```

If `pure-fb-nfsv4` is missing, re-sync `hub-portworx`.

Volumes that have waited since the install (Prometheus,
assisted-service, Perses) bind the moment the class exists, so **tlshd
has to be running first**. With several volumes arriving at once, tlshd
forks a process per handshake; its limit is 1Gi since oac-apps
[#258](https://github.com/CCI-MOC/oac-apps/pull/258), after it was
OOMKilled three times at 256Mi and every pending mount failed with
`mount.nfs: No such process`.

### 4.9 Object storage

`pure-cosi` and `object-storage-proxy` sync from main.

```
export KUBECONFIG=$HUB
oc get bucketclaims.objectstorage.k8s.io -A        # every claim Ready
dig +short s3.<hub domain>                         # the proxy's cluster IP, 172.30.x.x
oc -n portworx logs deploy/pure-cosi-driver --all-containers | grep -i -m5 realm   # no "Realm does not exist"
```

Wrong realm or endpoint values fail quietly: the only sign is pods
waiting for their bucket (BUILD.md I8). The `s3.<hub domain>` record
points at the proxy's ClusterIP, through a moc-aws PR.

### 4.10 Compliance: one marker and the hub's values

Every compliance component is on oac-apps main. One file switches them
all on for a hub, and the same marker covers its hosted clusters, because
a compliant hub carries only compliant clusters.

In one oac-apps PR:

1. `hosted-clusters/<hub>/compliance.yaml`, the marker. It may be empty;
   values in it apply to every hosted cluster.
2. `values/<hub>/local-cluster/<component>.yaml` for the hub's own
   components: `compliance-operator`, `compliance-node-hardening`,
   `platform-hardening`, `audit-logging`, `etcd-backup`, `rhacs`,
   `nfs-tls`, `namespace-guardrails-app`. Copy compliant-dev-infra's and
   change what the hub's name, networks and namespaces change.
3. `values/<hub>/hosted-clusters/<component>.yaml` for every hosted
   cluster (tailoring, guardrails, ACS, audit forwarding), and
   `values/<hub>/<cluster>/<component>.yaml` per cluster, as those
   clusters arrive (§6).

Three ApplicationSets then do the work, all gated on the marker:

| ApplicationSet | Deploys | Apps named |
|---|---|---|
| `hub-components-compliance` | the hub's own components, plus file integrity | `hub-<component>` |
| `compliance-clusters` | compliance-operator, file-integrity, platform-hardening, rhacs, audit-logging and namespace-guardrails-app to every managed cluster; nfs-tls to Portworx clusters | `<cluster>-<component>` |
| `compliance-gpu-clusters` | NFD and the GPU Operator to any cluster that has `values/<hub>/<cluster>/nvidia-gpu-operator.yaml` | `<cluster>-<component>` |

**Node hardening reboots every node.** It is about 380 MachineConfigs.
Agree a time, run the health check, pause the pools, let the PR merge,
then unpause:

```
oc patch mcp master --type merge -p '{"spec":{"paused":true}}'
oc patch mcp worker --type merge -p '{"spec":{"paused":true}}'
# merge, then:
oc get mc | grep -c '^75-'                                # about 380, once synced
oc patch mcp master --type merge -p '{"spec":{"paused":false}}'
oc patch mcp worker --type merge -p '{"spec":{"paused":false}}'
oc wait mcp/master --for=condition=Updated --timeout=180m
```

One node at a time, about 10 minutes each. To stop between nodes, pause
the pool again. A kubelet that stops reporting for more than 10 minutes
while its node answers can be restarted:
`oc debug node/<node> -- chroot /host systemctl restart kubelet`.

**After any MachineConfig roll, AIDE flags the machine-config daemon's
own files** (`/etc/machine-config-daemon/previous-logs/`) on the nodes
that rebooted. Re-initialise each, **one at a time**: the annotation
takes one node, and setting it again before the operator has acted
replaces the earlier one.

```
oc annotate fileintegrity all-nodes -n openshift-file-integrity \
  file-integrity.openshift.io/re-init=<node> --overwrite
oc get fileintegritynodestatuses -n openshift-file-integrity   # Succeeded on every node
```

`oac-apps/compliance/tools/aide-reinit.sh` does the loop. With `KUBECONFIG` set it only plans: it
lists the nodes AIDE reports Failed, prints the paths each Failed result
names, and marks any path the AIDE row in section 9.1 does not call expected.
`--apply` then annotates one node, waits for the operator to take the
annotation and for that node to report a newer Succeeded, and moves on. It
refuses while a MachineConfigPool is updating, and refuses on an unexpected
path until you look at it and pass `--accept-unexpected`. `--all` takes every
node (after a node was added or removed, 13.8). Look at the plan before you
apply: re-initialising makes whatever is on the node the new baseline.

### 4.11 ACS init bundle, by hand

The pull secret has to reach the add-on images, not only OpenShift's. The
install pulls OpenShift alone, so a pull secret from an account without
ACM and ACS entitlements installs fine and fails later, one image at a
time, as "denied: Token rejected by upstream registry". Check from any
node first:

```
oc debug node/<a worker> -- chroot /host bash -c '
  for i in rhacm2/thanos-rhel9:v2.17 advanced-cluster-security/rhacs-central-db-rhel9:5.0.0; do
    podman pull -q --authfile /var/lib/kubelet/config.json registry.redhat.io/$i >/dev/null && echo "ok   $i" || echo "FAIL $i"
  done'
```

Any FAIL: the account behind `hub-images/pull-secret` needs those
subscriptions, or use a pull secret from one that has them.

Then the hub's init bundle, once Central is up
(`oc -n stackrox rollout status deploy/central --timeout=30m`). It is a
credential: never commit it, and delete the file once applied.

```
umask 077; B=$(mktemp)
oc -n stackrox exec deploy/central -- roxctl central init-bundles generate <hub> \
  --insecure-skip-tls-verify \
  --password "$(oc -n stackrox get secret central-htpasswd -o go-template='{{index .data "password" | base64decode}}')" \
  --output-secrets - > $B
oc -n stackrox apply -f $B && rm -P $B
oc -n stackrox get securedcluster                         # Available within about 5 minutes
```

If the SecuredCluster is not Available after 5 minutes, the operator may
have given up just before the bundle arrived. Nudge it:
`oc -n stackrox annotate securedcluster stackrox-secured-cluster-services reconcile-nudge=$(date +%s) --overwrite`.

**A cluster registration secret instead, for clusters that do not exist
yet.** From ACS 5.0 the operator reads a Secret named
`cluster-registration-secret` (one key, `crs`) in the stackrox namespace,
runs a `crs` init container in the sensor pod, registers the cluster and
writes its own certificates. One CRS can onboard many clusters
(`--max-clusters 0`), so a hub could mint one, keep it in the secret
store, and let every new cluster register itself instead of someone
generating a per-cluster init bundle:

```
oc -n stackrox exec deploy/central -- roxctl central crs generate <name> \
  --insecure-skip-tls-verify --password "$(oc -n stackrox get secret central-htpasswd \
  -o go-template='{{index .data "password" | base64decode}}')" \
  --max-clusters 0 --valid-for 720h --output -
```

Two things to know before relying on it. **It only works for a cluster
Central has never seen:** on an already-registered cluster the handshake
is refused with "forbidden to use a Cluster Registration Certificate for
already-existing cluster" (tested on andalusia, 2026-11-25), so an
existing cluster that loses its certificates still needs an init bundle,
or must be deleted from Central first. And **it expires**: the default is
24 hours, so `--valid-for` has to cover the build window. Delivering it
through the secret store, as the rhacs chart's values ask, is not wired
up yet (MOC-issues #830).

### 4.11a A new SecuredCluster is refused as tainted (RHSB-2026-022)

`bootstrap/setup-acs.sh` in oac-apps (#454) does this workaround, deletes a
tainted SecuredCluster and applies the init bundle (4.11). It is not yet
run on a real cluster; the commands below are what it does.

Do this **before** the SecuredCluster is created, here and for every cluster
that joins the hub later. Under OLMv0 the ACS operator's `SecuredCluster` and
`Central` roles aggregate into the default `edit` and `admin` ClusterRoles, so
anyone with edit in a namespace (the OpenShift Pipelines `pipeline` account
included) could create a SecuredCluster, and the operator would bind its
sensor account to cluster-wide roles: a path to cluster-admin. Red Hat's
bulletin is [RHSB-2026-022](https://access.redhat.com/security/vulnerabilities/RHSB-2026-022)
and [KB 7151037](https://access.redhat.com/kb/7151037).

From operator 5.0.2 the operator checks this itself. On the first reconcile of
a SecuredCluster it reads the `edit` and `admin` ClusterRoles, and if either
can create one it logs `default edit or admin ClusterRole allows creating
securedclusters` and sets `Tainted=True`, reason `UnsafeRBAC`, with
`Irreconcilable=True`. Nothing is deployed. The operator only checks a new
resource: SecuredClusters that existed before the upgrade were not tainted
(compliant-dev-infra, compliant-dev-workload0, andalusia, se-prod-hub), and the
SE staging cluster's, created after it, was (2026-12-14). A tainted resource
does not recover by itself: fix the roles, then delete it and let Argo CD
recreate it from git.

There are two layers and they are separate. The admission policy stops the
write, and the ClusterRoles are what the operator reads, so the policy alone
does not clear a taint.

1. **Admission policy, every cluster that runs the operator.** The `rhacs`
   chart ships `rhacs-require-cluster-privileges` (oac-apps #421): a create or
   update of `centrals` or `securedclusters` is admitted only from a caller
   that can list all Secrets and update all Deployments cluster-wide. Argo CD's
   controller on a hub, `application-manager` on a workload cluster (Argo CD
   reaches it through the cluster proxy) and the operator all pass; a namespace
   editor does not. `tests/verify.sh -t t34` checks it exists and denies.

2. **The ClusterRoles, so the operator does not taint.**
   - **OpenShift 5.0:** not a target, so this is parked
     (MOC-issues #937; the closed oac-apps #422 has the change), and Red Hat
     may have a better fix by then. With it, you set
     `olm.roleAggregation.disable: true` in the cluster's
     `platform-hardening` values and OLM stops
     aggregating every operator's APIs into edit, admin and view except a
     default list of the ones we use, minus `platform.stackrox.io`, within
     about 15 seconds. An operator installed later is not on the list, so add
     its group and kind or its APIs stop reaching edit, admin and view.
   - **OpenShift 4.22:** the OLMConfig has no `roleAggregation` field
     (4.22.22, 4.22.24 and 4.22.25 payloads checked), and the chart setting
     fails to apply there ("field not declared"), so leave it off. Until an
     OpenShift release carries it, strip the aggregation from the four
     generated ACS roles **just before the SecuredCluster is created**:

     ```
     for r in centrals securedclusters; do
       oc label clusterrole $r.platform.stackrox.io-v1alpha1-edit  rbac.authorization.k8s.io/aggregate-to-edit-
       oc label clusterrole $r.platform.stackrox.io-v1alpha1-admin rbac.authorization.k8s.io/aggregate-to-admin-
     done
     # both should print False (checked within 15 seconds)
     for r in edit admin; do oc get clusterrole $r -o json | python3 -c 'import sys,json; d=json.load(sys.stdin); print("'$r'", any("securedclusters" in (x.get("resources") or []) and "create" in (x.get("verbs") or []) for x in d["rules"]))'; done
     ```

     OLM puts the labels back within about three minutes (seen on
     2026-12-14), so create the SecuredCluster at once, or delete the tainted
     one so Argo CD recreates it. The check runs on creation only, so the
     resource stays untainted after the labels return. That also means the
     exposure returns, which is why the admission policy is not optional.

To recover a SecuredCluster that is already tainted: do step 2 for the
cluster's OpenShift version, then
`oc -n stackrox delete securedcluster stackrox-secured-cluster-services`. Argo
CD recreates it within a minute or two (self-heal); if it does not, hard
refresh the cluster's `rhacs` application. Done on the SE staging cluster on
2026-12-14 (Available and Deployed within three minutes, sensor certificates
refreshed from Central). `tests/verify.sh -t t35` fails on a tainted resource.

### 4.12 Record the etcd backup volume outside the hub

So the backup is findable without the hub: patch its PV to `Retain`, look
up the volume's name on the FlashBlade, and record it in Secrets Manager
as `cluster/<hub>/etcd-backup-volume`. The commands are in the
etcd-backup chart's `values.yaml`. Repeat if the claim is ever recreated,
since the name changes with it. The compliance evidence PVs should be
`Retain` too.

### 4.13 LVM Storage on the workers

For the hosted clusters' etcd (MOC-issues #772): each worker's second
disk is encrypted against Tang at install and opened as
`/dev/mapper/lvms` before kubelet starts (4.2), and `lvmcluster.yaml`
points the device selector at it (4.6). `node-labels` marks every worker,
and the hosted-cluster chart's default `lvms-vg0` class is used, so the
hosted-clusters values set no etcd storage class. Hosted etcd on
FlashBlade NFS is test-only: it failed on a stale NFS lock (§9).

### 4.14 Scan, tailor, verify

Scans run nightly at 01:00. To scan now:

```
export KUBECONFIG=$HUB
for s in $(oc -n openshift-compliance get compliancescans -o name); do
  oc -n openshift-compliance annotate $s compliance.openshift.io/rescan= --overwrite
done
oc -n openshift-compliance get compliancescans                # all DONE, about 15 minutes
oc -n openshift-compliance get compliancecheckresults -l compliance.openshift.io/check-status=FAIL
```

**Archive the first results as the hub's baseline**, in
`tests/baseline-<hub>.txt`.

Then `verify.sh`, which checks what the steps above set up: FIPS, TLS,
the scans, ACS, the registry allowlist, SCCs, etcd backups, file
integrity, LUKS and Tang on every disk, OAuth token timeouts, chrony, the
API audit profile, USBGuard, default-deny NetworkPolicies, and the
admission policies on Deny. It also checks that the monitoring those rely
on actually works - that alerts have a destination (T-26), that no
ServiceMonitor is being rejected (T-27), and that every PrometheusRule is
loaded by a ruler and evaluating (T-28) - because each of those fails
silently and leaves the rest looking healthy.

```
cd ~/oat/oac-apps/compliance/tests
KUBECONFIG=$HUB ./verify.sh
```

BUILD.md Part 1 step 7 also has admission-policy dry runs, which create
nothing: a cleartext FlashBlade StorageClass and four non-compliant
HostedClusters and NodePools must each be denied, and the compliant ones
accepted.

**What a hub does not pass, and why.** compliant-dev-infra's baseline is
**3 distinct rules** (2026-11-24), all known:

| Rule | Status |
|---|---|
| `kubeadmin-removed` (also CIS) | **Known gap.** The kubeadmin login is a shared account, so the audit log cannot tell who used it (AC-2, IA-2). Removing it safely needs an SSO cluster-admin group first, and a break-glass path for when SSO is down: §11.4 has the order, §11.2 the credential |
| `configure-network-policies-namespaces` (also CIS) | **TBD for production.** Counted on this hub 2026-11-27: of 36 in-scope namespaces, 10 were already closed and 26 were not. Eight hold no pods, so a default-deny costs nothing; two are HyperShift control-plane namespaces that HyperShift reconciles; the rest need their traffic measured, and a wrong egress rule cuts off a hub component. Measure with ACS, not by guessing, and read §12 first: its generator produces **ingress only**, so egress comes from the flow data by hand. As of 2026-11-30 the eight pod-free namespaces and the ingress half of twelve more are closed (oac-apps #306, #308); the rule stays accepted because T-25 wants both directions and egress is unwritten |
| `cluster-wide-proxy-set` | **POA&M.** None planned |

Rules that used to fail and are now fixed by the charts are listed in
compliant-dev-infra/RUNBOOK.md; if one
reappears, that table says what closed it.

**`verify.sh` T-25 looks at the same ground from the other side.** The
scan rule asks whether a namespace has any NetworkPolicy; T-25 asks
whether every pod in it is denied both directions by default, which is
the property that matters. Namespaces under the gap above are listed in
`tests/networkpolicy-default-deny-accepted.txt` with a reason and WARN;
anything else fails. Keep that file honest: a namespace belongs in it
because its traffic has not been measured yet, not because the check is
inconvenient.

---

## 5. Hosted clusters: what the hub needs first

**The hub passes `verify.sh` first,** with every FAIL fixed or recorded
as known (4.14), and its ACS Central Available. The hub holds a hosted
cluster's control plane and data, so it is shown hardened before any
cluster goes on it. A cluster's PR can be written while that is being
done; it waits for two approvals anyway.

```
export KUBECONFIG=$HUB
oc -n openshift-gitops get applications.argoproj.io      # all Synced, Healthy
oc -n stackrox get central                               # Available
oc get validatingadmissionpolicybinding compliant-hosted-clusters \
  -o jsonpath='{.spec.validationActions}{"\n"}'           # ["Deny"]
```

| # | What | Repo |
|---|---|---|
| 5.1 | Agent install service and FIPS discovery image | `oac-apps` |
| 5.2 | Hub-wide values for every hosted cluster: FIPS, node hardening, audit profile, registry allowlist, import allowlist, token timeouts | `oac-apps` `hosted-clusters/<hub>/values.yaml` |
| 5.3 | Zones for hosted clusters (`hcp.<zone>`, `hcp-int.<zone>`), an external-dns user, ESO prefixes | `moc-aws` |
| 5.4 | cert-manager may answer DNS-01 in those zones | `moc-aws` |
| 5.5 | Wildcards to the hosted-clusters router, for Ignition, Konnectivity, OAuth and the agents' `api` checks | `moc-aws` |
| 5.6 | Compliance values for all hosted clusters (4.10 step 3), including `forwarder.remote.hubIngressCA: false` when the hub's apps certificate is publicly issued | `oac-apps` |

The hub's `router-hosted-clusters` Service must hold its pinned MetalLB
address. If the Service and the pinned pool are created in the same
second at bootstrap, the Service can take an address from the default
pool instead, and MetalLB never moves an assigned address; the agents
then cannot download their ignition. Delete the Service and let the
ingress operator recreate it.

---

## 6. A workload cluster

Upstream: oac-apps `docs/workload-cluster-deployment.md`. Why each step:
[BUILD.md](BUILD.md) Part 2.

### 6.1 Requests, in parallel

| # | What | Repo |
|---|---|---|
| 6.1.1 | The cluster's values: name, NodePools, agent selectors, network, release | `oac-apps` `hosted-clusters/<hub>/<cluster>/` |
| 6.1.2 | One storage NIC with `never-default`, or a reboot can put `br-ex` on the wrong NIC | same |
| 6.1.3 | `podPidsLimit` for the pool if its nodes have many cores (see §9, multus) | same |
| 6.1.4 | A Keycloak client, redirect URI from the HostedCluster's `oauthCallbackURLTemplate` with `mocsso` | `moc-keycloak` |
| 6.1.5 | A FlashBlade realm, if the cluster gets storage | `everpure-moc` |

Hold the cluster's `hosted-clusters` entry back until its workers are
ready: Argo starts the control plane as soon as the entry exists.

### 6.2 Workers

Boot them from **this hub's** discovery ISO:

```
export KUBECONFIG=$HUB
oc get infraenv -n hardware-inventory hardware-inventory -o jsonpath='{.status.isoDownloadURL}{"\n"}'
```

A BMC may refuse to mount that URL itself if it does not trust the hub's
Let's Encrypt certificate. What worked on Lenovo XCC: open the BMC's web
console, download the ISO, mount it with "Mount media from client" (keep
the tab open until the Agent registers), then a one-time CD boot over
Redfish.

**Wipe the disks before approving, and keep the record.** This is by hand
(decided 2026-11-25): ESI is being moved away from, and RHOSO18's Ironic,
which would bring automated cleaning back, is still an open evaluation
(MOC-issues #793). The discovery ISO runs from memory, so wiping the boot
disk is fine. On each (`ssh core@<ip>` with the cluster key):

```
{ hostname; date -u
  echo "== before"; lsblk -d -o NAME,SIZE,MODEL,SERIAL
  for d in $(lsblk -dn -o NAME -e 7,11); do
    sudo wipefs -a /dev/$d && sudo blkdiscard -f /dev/$d && echo "wiped and discarded /dev/$d"
  done
  echo "== after"; lsblk -d -o NAME,SIZE,MODEL,SERIAL
  for d in $(lsblk -dn -o NAME -e 7,11); do
    echo "/dev/$d signatures: $(sudo wipefs /dev/$d | tail -n +2 | wc -l | tr -d ' ') found"
  done
} | tee ~/wipe-<node>.txt
sudo systemctl restart agent.service      # re-read the empty disks; no reboot needed
```

**Keep every `wipe-<node>.txt`.** 800-171 3.8.3 wants the sanitization
record, not just the sanitization, and the record is the part that gets
forgotten: compliant-dev-infra's own six nodes have none, because the
wipe was described as a precondition rather than a step with an output
(the two SD665s that became workload0's workers do, in
`~/work/drafts/sd665-wipe/`, and MOC-R4PCC06U11-N01 does, in
`~/work/drafts/sd530-wipe/`). Note that `blkdiscard` is roughly SP 800-88
*Clear*; a drive's own sanitize or crypto-erase is *Purge*, which a
cluster holding CUI may need instead. **TODO:** confirm which level
applies with the authorizing official.

oac-infra's `infra/update-agents.yaml` already approves, labels and names an
Agent by its MAC (from OpenStack, or `mac_addr` in `00hosts.yaml`). It has
not been tried on these workers, so the by-hand steps below stay until it is.

Approve and label them. This is how it was done the first time, picking
by product name, and it is kept here only because the warning below is
about it -- do not run it:

```
oc -n hardware-inventory get agents
for a in $(oc -n hardware-inventory get agents -o name); do
  p=$(oc -n hardware-inventory get $a -o jsonpath='{.status.inventory.systemVendor.productName}')
  case $p in *<model>*)
    oc -n hardware-inventory patch $a --type merge -p '{"spec":{"approved":true}}'
    oc -n hardware-inventory label $a --overwrite massopen.cloud/cluster=<cluster> openstack/resource-class=<class>
  esac
done
```

**Product name stops being a safe selector the moment the InfraEnv holds
two clusters' machines of the same model**, which it now does. When
MOC-R4PCC06U11-N01 was added to `compliant-dev-workload0` on 2026-12-04,
the hub's own three SD530 workers still had Agent records in this same
InfraEnv, `disconnected-unbound` and matching `*SD530*`. The loop above
would have approved all four and labelled them for workload0, which is
enough for a NodePool to bind a live hub worker and reinstall it.

Read the list first and patch the one Agent by name:

```
oc -n hardware-inventory get agents -o custom-columns=\
NAME:.metadata.name,HOST:.status.inventory.hostname,\
PRODUCT:.status.inventory.systemVendor.productName,\
APPROVED:.spec.approved,CLUSTER:.metadata.labels.massopen\.cloud/cluster
oc -n hardware-inventory patch agent <name> --type merge -p '{"spec":{"approved":true}}'
oc -n hardware-inventory label agent <name> --overwrite \
  massopen.cloud/cluster=<cluster> openstack/resource-class=<class>
```

The Agent's `hostname` is its discovery NIC's MAC with dashes, so it
identifies the machine without trusting the model: check it against the
NIC MACs the BMC reports (`/redfish/v1/Systems/1/EthernetInterfaces/NIC3`
and `NIC4` on these SD530s, which are the Mellanox ports; NIC1 and NIC2
are the onboard ones and are down).

**The Redfish calls that work on these XCCs.** The firmware (TEI3C4M
5.00, 2021) has no `VirtualMedia.InsertMedia`, only the Oem
`LenovoRemoteMapService`, which wants NFS or CIFS. So the ISO goes in
through the web console at `https://<bmc>` as above, and only the boot
and the reset are Redfish. Check the mount is visible first: the applet's
media shows as `Remote1` with `Inserted: true` and `ConnectedVia:
Applet`, while `EXT1`-`EXT4` stay `NotConnected`.

```
BMC=<bmc addr>; U=root
curl -sk -u "$U:$PW" https://$BMC/redfish/v1/Managers/1/VirtualMedia/Remote1 \
  | jq '{Inserted, ConnectedVia}'                      # true / Applet
curl -sk -u "$U:$PW" -X PATCH https://$BMC/redfish/v1/Systems/1 \
  -H 'Content-Type: application/json' -H 'If-Match: *' \
  --data '{"Boot":{"BootSourceOverrideEnabled":"Once","BootSourceOverrideTarget":"Cd"}}'
curl -sk -u "$U:$PW" -X POST \
  https://$BMC/redfish/v1/Systems/1/Actions/ComputerSystem.Reset \
  -H 'Content-Type: application/json' --data '{"ResetType":"ForceRestart"}'
```

`Once`/`Cd` is enough; `UefiTarget` is not needed and
`UefiTargetBootSourceOverride@Redfish.AllowableValues` is null on this
firmware, so there is nothing to aim it at. The PATCH returns 200 and the
reset 204. **Keep the console tab open until the Agent registers**: the
mount belongs to the applet and goes when the tab does.

**Two M.2 bays, one disk, and that is the mirror.** Redfish reports both
bays populated and healthy on every SD530 checked (480 GB Micron
MTFDDAV480TDS, two serials), while the Agent's inventory lists exactly
one disk, `sda` at 447 GiB, plus the virtual CD. That is not a missing
disk. The controller is a **ThinkSystem M.2 with Mirroring Enablement
Kit** and it presents a single RAID1 volume:

```
curl -sk -u root:$PW https://$BMC/redfish/v1/Systems/1/Storage/M.2_Slot7 \
  | jq '.StorageControllers[] | {Name, SupportedRAIDTypes}'
# "ThinkSystem M.2 with Mirroring Enablement Kit", ["RAID1"]
curl -sk -u root:$PW https://$BMC/redfish/v1/Systems/1/Storage/M.2_Slot7/Volumes/0 \
  | jq '{RAIDType, CapacityBytes, drives: (.Links.Drives|length), Status}'
# RAID1, 480 GB, 2 drives, Enabled/OK
```

**But it is not on everywhere, and the difference was never written
down.** Measured across all five SD530s in use, 2026-12-04:

```
MOC-R4PCC06U03-N02  hub worker        0 volumes   RAID disabled
MOC-R4PCC06U03-N03  hub worker        0 volumes   RAID disabled
MOC-R4PCC06U03-N04  hub worker        0 volumes   RAID disabled
MOC-R4PCC06U11-N01  workload0 worker  RAID1 480GB, 2 drives, OK
MOC-R4PCC06U13-N01  workload0 worker  RAID1 480GB, 2 drives, OK
```

**Both settings are deliberate, and which one you want depends on the
cluster's job.** A hub worker runs LVM Storage, and each hosted cluster's
etcd is a volume in its group (4.13, 13.1). That needs a whole second
disk, so the mirror has to come apart to expose both M.2s:

```
# on a hub worker
lsblk -d -o NAME,SIZE,MODEL,SERIAL
# sda 447.1G MTFDDAV480TDS 2934B9A5   <- lvms_drive_wwn
# sdb 447.1G MTFDDAV480TDS 2934BD73   <- install_drive_serial
vgs    # vg0  1 PV  447.11g
```

The two serials are the `install_drive_serial` and `lvms_drive_wwn` pair
in `hub-images/group_vars/<hub>/vars.yml`. With RAID1 on there is one
device and no second disk to give the volume group, and the LVMCluster
goes Failed with "the volume group vg0 does not exist".

A hosted-cluster worker hosts no control planes and has no `lvmcluster`
values, so it needs no second disk. **Leave its RAID1 on**: the root disk
is then mirrored for free, and U11-N01 proves the path works, having
installed, taken LUKS over Tang and come up Ready with the volume
underneath.

So: RAID off on hub workers, RAID on everywhere else. Check which you
have before installing, because nothing downstream will tell you.

**Turning it off needs no console.** Redfish has no action on the volume,
but the mirroring kit's delete flag is a BIOS attribute. Check the node's
identity by serial first, then:

```
B=https://$BMC/redfish/v1/Systems/1
curl -sk -u root:$PW -X PATCH $B/Bios/Pending -H 'Content-Type: application/json' \
  -d '{"Attributes":{"M2MirroringKitConfigurationUtility__Slot7_Delete":"Yes"}}'
curl -sk -u root:$PW -X POST $B/Actions/ComputerSystem.Reset \
  -H 'Content-Type: application/json' -d '{"ResetType":"ForceRestart"}'
```

- The settings object is `/Bios/Pending`. A PATCH to `/Bios/Settings`
  returns success and stages nothing.
- The flag resets itself to `No` once applied, and the controller's
  `CurrentVDName` goes empty.
- **Redfish keeps listing the volume** (`Storage/M.2_Slot7/Volumes`)
  after it is gone. Do not wait for the count to drop; boot the wipe
  image (13.2) and read the disk table. Tried on U19-N02 on 2026-12-17:
  `lsblk` showed two 447.1G disks.
- This destroys the mirror. Do it before the wipe, so both disks get
  wiped and recorded.

**Putting the mirror back** (node off, both disks are about to be erased).
Copy the settings from a node that still has its volume: read
`Slot7_CurrentVDName`, `CurrentVDRAIDLevel` and `CurrentVDStripeSize` from
its `/Bios`. The SD530s here are `VD_R1_1`, RAID1, 64K, 447GB.

```
curl -sk -u root:$PW -X PATCH $B/Bios/Pending -H 'Content-Type: application/json' \
  -d '{"Attributes":{"M2MirroringKitConfigurationUtility__Slot7_Name":"VD_R1_1",
  "M2MirroringKitConfigurationUtility__Slot7_RAIDLevel":"RAID1",
  "M2MirroringKitConfigurationUtility__Slot7_StripeSize":"StripeSize_64K",
  "M2MirroringKitConfigurationUtility__Slot7_Create":"Yes"}}'
curl -sk -u root:$PW -X POST $B/Actions/ComputerSystem.Reset \
  -H 'Content-Type: application/json' -d '{"ResetType":"On"}'   # or ForceRestart
```

It is applied at POST (about a minute). `Create` goes back to `No` by
itself, and `CurrentVDName`, `CurrentVDRAIDLevel`, `CurrentVDState` and
`CurrentVDCapacity` fill in (`VD_R1_1`, `RAID1`, `Functional`, `447GB`).
Without these attributes the defaults would build a RAID0 named `New_VD`.
Tried on U19-N02 on 2026-12-18. The node has no OS then, so power it off.

**Reused data disks can carry old RAID metadata.** Turning RAID off in the
BIOS leaves whatever metadata the disks already hold, and Linux assembles
it. On 2026-12-14 T-19 failed on `MOC-R4PCC06U03-N04` for this reason: its
two data disks (Intel `SSDSC2KG960G8R`, not the Micron `MK000960GWJPP` of
N02 and N03) came up as `ddf_raid_member` and three unused md arrays
(`md125` to `md127`), with no filesystem and no mounts. Check before
installing, and wipe if present:

```
# on the node: any md device, or a RAID signature on a data disk
cat /proc/mdstat
lsblk -d -o NAME,SIZE,MODEL,FSTYPE      # FSTYPE ddf_raid_member / linux_raid_member
# only if nothing mounts or holds them
mdadm --stop /dev/md125 /dev/md126 /dev/md127    # whatever mdstat lists
wipefs -a /dev/sdc /dev/sdd
blkid -p /dev/sdc /dev/sdd              # exit 2 = no signature (lsblk may stay stale)
```

`verify.sh -t t19` reports it as an unencrypted filesystem. Nothing in git
records the wipe, and it is permanent, so a reinstall of that node starts
clean.

Where the volume exists, LUKS sits on top of the mirror. A volume
reporting one drive, or `Degraded`, is a failed M.2 and a root disk with
no redundancy left, which nothing in OpenShift will tell you.

MOC-issues #857 is about the *additional* drive slots, which this
controller cannot RAID -- not the boot pair. Do not read a single `sda`
as the absence of a mirror.

If a machine ever does enumerate two eligible disks, the assisted
installer picks one itself and the choice is not stable across
reinstalls. Check, and pin it:

```
oc -n hardware-inventory get agent <name> -o json | jq -r \
  '.status.inventory.disks[] | "\(.name) \(.sizeBytes/1073741824|floor)GiB eligible=\(.installationEligibility.eligible) \(.id)"'
# two eligible disks: pin the one you mean, by its by-path id
oc -n hardware-inventory patch agent <name> --type merge \
  -p '{"spec":{"installationDiskID":"/dev/disk/by-path/pci-0000:03:00.0-ata-1.0"}}'
```

### 6.3 The cluster

Merge the `hosted-clusters` entry. The ApplicationSet creates the
HostedCluster and NodePool, and the hub's admission policy checks them.

```
oc -n clusters get hostedcluster <cluster> -o jsonpath='{.spec.fips} {.spec.configuration.apiServer.audit.profile}{"\n"}'
# true WriteRequestBodies
oc -n clusters get hostedcluster,nodepool                 # Available, all nodes (about an hour)
```

If the sync fails with a `compliant-hosted-clusters` message, fix the
values, not the policy.

Get its admin kubeconfig for the next steps. It is a credential: keep it
out of repos and delete it when done.

```
umask 077; W0=$(mktemp)
oc -n clusters extract secret/<cluster>-admin-kubeconfig --keys=kubeconfig --to=- > $W0
KUBECONFIG=$W0 oc get nodes
```

**Check the new worker before moving on.** Four things, and three of
them are silent when wrong. Measured on MOC-R4PCC06U11-N01 after it
joined, 2026-12-04:

```
oc debug node/<node> -q --image=registry.access.redhat.com/ubi9/ubi-minimal \
  -- chroot /host /bin/bash -c '
ip -4 route show default
ip -br -4 addr show | grep -E "br-ex|br-storage"
ls /sys/class/net/br-storage/brif/
grep -c nameserver /etc/resolv.conf
for d in $(lsblk -pnlo NAME,FSTYPE | awk "\$2==\"crypto_LUKS\"{print \$1}"); do
  clevis luks list -d $d; done
cat /proc/sys/crypto/fips_enabled'
```

- **Exactly one default route, via `br-ex`.** Two means the storage port
  took one from DHCP and the guard is not applying (6.1.2). This is the
  one that bites after a reboot rather than at install.

  **What actually holds this is the NNCP, not the MachineConfig.** Verified
  on both of workload0's general workers, 2026-12-04. The NNCP sets
  `auto-gateway: false` and `auto-dns: false` on `br-storage`, and nmstate
  writes those out as `never-default=true` and `ignore-auto-dns=true` in
  `br-storage.nmconnection`. That is the whole of the protection. The
  `80-storage-never-default` MachineConfig ships an `.nmconnection` for each
  candidate storage port, but once nmstate enslaves the port to the bridge
  it **rewrites that port's file** down to `controller=br-storage` +
  `[bridge-port]` with no ipv4 section at all, so the shipped guard for the
  port in use is gone from disk. Only the file for the port the node did not
  use still carries it:

  ```
  # grep -l never-default /etc/NetworkManager/system-connections/*.nmconnection
  br-storage.nmconnection      <- nmstate, from the NNCP: this is the live one
  ens6f1np1.nmconnection       <- MachineConfig, dormant (unused port)
  # ens5f1np1 is the port in use, and its file has no ipv4 section
  ```

  So an NNCP written without `auto-gateway: false` gets two default routes
  and the MachineConfig does **not** save it. Read the bridge's settings,
  never the port's, when checking this:
  `nmcli -g ipv4.never-default,ipv4.ignore-auto-dns connection show br-storage`.
  Both must be `yes`. Grep the files only with `sudo` — they are mode 600,
  and a plain grep finds nothing and looks like an absent guard.
- **`br-storage` exists with the uplink as a port.** `brif/` should list
  the storage NIC and a veth. A bridge with no port is the portworx list
  failure in 13.1, which reaches nothing and reports nothing.
- **The storage port adds no nameserver.** Do not count them: a healthy
  node's `/etc/resolv.conf` holds one to three (measured 2026-12-15: one on
  workload0, two on the dev and SE hubs' workers and on se-core, three on the
  dev hub's masters). What matters is `ipv4.ignore-auto-dns` being `yes` on
  `br-storage`, as above. `verify.sh -t t36` checks the default route, the
  bridge and both settings on every node.
- **LUKS2 over Tang on root, and `fips_enabled` 1.**

  **Root encryption comes from the hub's `hosted-clusters/<hub>/values.yaml`,
  and a hub whose values lack it builds unencrypted workers without saying
  so.** Since oac-apps #448 (2026-12-17) the hosted-cluster chart reads a
  hub-level `rootDiskEncryption.clevis` (Ignition's clevis stanza: the hub's
  Tang servers and thumbprints) and gives every Agent pool a
  `98-root-luks-tang` MachineConfig. A pool opts out with
  `rootDiskEncryption: false`; a pool that defines its own
  `98-root-luks-tang` keeps that one. Both hubs set it (dev: `tang.massopen.cloud`;
  SE: `tang1`, `tang2`, `tang3` at `se.massopen.cloud`, threshold from the
  hub's file). The `clevis luks list` loop above prints nothing for an
  unencrypted node, which reads like a pass. SE staging's
  `se-staging-workload0-worker` was built before #448, with no LUKS entry
  (found 2026-12-15, T-19: "no LUKS devices" on both workers); its Tang servers
  were reachable, so that was not a network fault. Check any pool:

  ```
  oc -n clusters get nodepool <pool> -o jsonpath='{.spec.config[*].name}{"\n"}'
  # an encrypted pool lists 98-root-luks-tang
  ```

  Before relying on it, from a worker:
  `curl -s -m 5 -o /dev/null -w '%{http_code}' http://<tang>/adv` must print
  200. The entry applies **only at a node's first boot** and wipes the disk,
  so a pool built before #448 stays unencrypted until its nodes are replaced
  (staging is in that state; whether it has been rebuilt since is not
  checked here). Then `verify.sh -t t19` against the cluster must pass. If the
  hub's values lack `rootDiskEncryption`, add it there, not per pool.

**Both of the node's addresses change, and for different reasons.** The
machine-network address changes between discovery and the installed node:
MOC-R4PCC06U13-N01 was reachable at 10.20.20.156 while running the live
ISO and came back at 10.20.20.162 on `br-ex`. Take the post-install
address from `oc get node <name> -o jsonpath='{.status.addresses}'`, not
from the agent inventory or your shell history, or the first post-join ssh
fails with "Network is unreachable" and reads like a VPN or node fault.

**The storage address changes when the NIC joins the bridge.** It held
10.9.12.27/24 from the discovery-time DHCP profile and came back as
10.9.12.28/24 on `br-storage`, because the bridge is a new DHCP client.
Expected, and harmless as long as it stays outside the whereabouts pool
the chart hands to Portworx and object-storage-proxy (.131-.250 on this
realm). Do not record the pre-bridge address anywhere as the node's
storage address.

**If a test Application is managing any of this, delete it before the
real one appears.** The gateway on compliant-dev-workload0 was deployed
by a hand-made Argo app pointed at a PR branch, with `prune` and
`selfHeal` on. Merging the PR adds the cluster label the ApplicationSet
selects on, so a second app starts managing the same objects and the two
fight. Delete the test app first, and orphan its resources so there is no
gap:

```
oc -n openshift-gitops delete applications.argoproj.io <test-app> --cascade=orphan
```

Use the full `applications.argoproj.io`. Plain `oc delete application`
resolves to `applications.app.k8s.io` and answers `NotFound`, which reads
like the app is already gone.

### 6.4 OIDC keys, SSO, certificates

1. **OIDC keys.** HyperShift sets the issuer; upload the keys before
   external-secrets and cert-manager need AWS, or cert-manager backs off
   and the ingress certificate is not issued:

   ```
   cd ~/oat/oac-apps
   KUBECONFIG=$W0 AWS_PROFILE=$CO CLUSTER_NAME=<cluster> bootstrap/setup-oidc.sh -f -n
   curl -s https://oac-clusters-oidc.s3.us-east-1.amazonaws.com/<cluster>/.well-known/openid-configuration | jq .issuer
   ```

2. **SSO** needs nothing beyond the Keycloak client (6.1.4) and
   `oauth.mocsso.enabled: true` in the values. HyperShift removes
   kubeadmin once oauth-openshift is up. The OAuth route is internal: log
   in over the VPN.

3. **Certificates and secrets** sync from main.

   ```
   KUBECONFIG=$W0 oc get clustersecretstore,clusterissuer      # Valid, Ready
   KUBECONFIG=$W0 oc -n openshift-ingress get certificate      # Ready within a few minutes
   ```

### 6.5 Compliance

Automatic: the cluster is in the hub's `all-managed-clusters` placement,
the hub has the marker, so `compliance-clusters` (4.10) deploys its
components as soon as it joins. What is left is per cluster:

1. **Its values**, if it needs any beyond the hub-wide ones:
   `values/<hub>/<cluster>/<component>.yaml`. A new operator namespace
   brings `resource-requests-quota` and the limits rules with it until
   its guardrails are added.
2. **Its ACS init bundle**, generated on the hub's Central as in 4.11 but
   applied with the cluster's kubeconfig, and
   `securedCluster.clusterName` set in its rhacs values. This is the
   by-hand step that MOC-issues #830 is about replacing with delivery
   through the secret store. **A new cluster is the only place the
   automated path can be tested**, because a cluster registration secret
   is refused for a cluster Central already knows (4.11), so it is worth
   deciding which way to go before registering one rather than after.
3. **Audit forwarding:** add the cluster to the hub's audit-logging
   `auditWriters.clusters`, and to the hub's etcd-backup
   `hostedClusters`, which gives it a nightly snapshot CronJob on the
   hub.

```
KUBECONFIG=$W0 oc -n openshift-logging get clusterlogforwarder   # Ready
```

If an Argo app for the cluster goes Unknown after guardrails sync, a
NetworkPolicy may have cut the cluster off from the hub, and Argo cannot
reach it to fix it. Delete that policy with the cluster's own kubeconfig.

### 6.6 Scan and verify

```
for s in $(KUBECONFIG=$W0 oc -n openshift-compliance get compliancescans -o name); do
  KUBECONFIG=$W0 oc -n openshift-compliance annotate $s compliance.openshift.io/rescan= --overwrite
done
KUBECONFIG=$W0 oc -n openshift-compliance get compliancecheckresults -l compliance.openshift.io/check-status=FAIL
HUB_KUBECONFIG=$HUB KUBECONFIG=$W0 ./verify.sh
rm -P $W0
```

`HUB_KUBECONFIG` is needed: a hosted cluster's control-plane checks, its
Central and its etcd backups are all read from the hub.

**Expect** 2 distinct rules on a hosted cluster
(compliant-dev-workload0's baseline): `cluster-wide-proxy-set`, the same
POA&M as the hub, and `configure-network-policies-namespaces` for the
namespaces whose traffic has not been measured yet. Archive the first
results as that cluster's baseline.

A `t19` failure such as `unencrypted filesystem(s): /dev/sdb
ddf_raid_member /dev/md126p1 vfat` is **not** expected. It is old RAID
metadata on a reused data disk, which Linux has assembled into an old
array, and not the node's own EFI partition (that is on the install
disk and is never flagged). Wipe it as in 6.2, "Reused data disks can
carry old RAID metadata", and keep the output. Seen on
`moc-r4pcc06u17-n01` of se-prod-workload0 (2026-12-17): two spare
120 GB SSDs, one with DDF metadata and a degraded old array.

### 6.7 Rebuilding a hosted cluster under its own name

A hosted cluster cannot go back to an older release, so a downgrade is a
rebuild. Done for andalusia on 2026-12-15 (5.0.4 back to 4.22.22); it took
about two hours because of the three leftovers below (MOC-issues #946). Each
is also a row in the known-failures table (section 9).

**Tear down, in this order:**

1. Delete the HostedCluster (and its NodePools) from the hub, and wait until
   its namespace `clusters-<name>` is gone on the hub.
2. **On the infra cluster, delete any LoadBalancer Service still in
   `clusters-<name>`** (`oc -n clusters-<name> get svc`). The old router's
   Service keeps the only address in the `<name>-ingress` MetalLB pool, and
   the new cluster's router stays `<pending>` with `AllocationFailed: no
   available IPs`. If the new Service still shows `<pending>` after the
   address frees, delete the two `kubevirt-cloud-controller-manager` pods in
   `clusters-<name>` on the hub.
3. Delete the ManagedCluster, and delete the cluster from Central
   (`DELETE /v1/clusters/<id>`). Central refuses a registration secret for a
   cluster it already knows (4.10).

**Bring up, in this order:**

1. Let the ApplicationSet create the HostedCluster from git.
2. Upload the OIDC keys with `-f` as soon as the API answers (6.4), before
   external-secrets and cert-manager start failing.
3. Make a registration secret for the new cluster
   (`roxctl central crs generate <name> --max-clusters 1 --valid-for 24h`),
   put it in `stackrox/cluster-registration-secret`, and apply the 4.11a
   recovery (strip the four role labels, delete the SecuredCluster) so the
   operator does not taint it.
4. If `<name>-namespace-guardrails-app` fails with `namespaces
   "open-cluster-management-addon-observability" not found`, create that
   namespace in the new cluster and start a new sync of the app. It waits on
   a label that needs the ingress certificate, which needs the egress policy
   the app creates.
5. Rescan, run `tests/verify.sh`, and replace `tests/baseline-<name>.txt`.

---

## 7. A GPU hypervisor cluster

A workload cluster whose GPUs go to KubeVirt VMs rather than to pods.

1. **Values:** `values/<hub>/<cluster>/nvidia-gpu-operator.yaml` with
   `sandboxWorkloads` on and `defaultWorkload: vm-passthrough`, and
   `nfd-operator.yaml`. `enableTaints` depends on whether the cluster has
   a worker that is not a GPU node: `false` if every node is one, because
   the taint would leave platform pods Pending with nowhere to go, and
   `true` once there is somewhere for them to go, which is what keeps
   ordinary work off hardware that costs money (oac-apps #366, #371).
   Turning it on is subject to 7.1 below. That file's
   existence is what puts the cluster in `compliance-gpu-clusters`
   (4.10). Not the `massopen.cloud/feature-gpu` label: that placement
   also installs RHOAI, serverless, service mesh and Kueue, and starts
   the operator in container mode, which claims the GPUs for pods.
2. **HyperConverged**, in the openshift-virtualization chart values:
   `permittedHostDevices` for the GPU's PCI id, and `maxHotplugRatio: 1`.
   At the default 4, QEMU refuses GPUs to VMs over 63 vCPUs.
3. **`vfio_iommu_type1` at boot**, a NodePool MachineConfig. The GPU
   Operator's VFIO manager loads `vfio-pci` but not this backend, so
   passthrough needs both: the binding from the operator and the module
   from git. Without it the node still advertises its GPUs and only a
   VM's start fails, which is why `verify.sh` T-07 checks
   `/sys/module/vfio_iommu_type1` on each passthrough node.
4. About a minute after the operator is Succeeded, each node advertises
   its GPU resource and every GPU is on `vfio-pci`.
5. `../vms/gpu/test-gpu-vm.sh` with `NAMESPACE=gpu-test GPU_COUNT=1`
   claims a billable GPU while it runs and deletes the VM on exit. Delete
   the namespace after.
6. **Scan fallout:** quotas for `nvidia-gpu-operator` and `openshift-nfd`;
   the operator's DaemonSets (no limits) and its nine `nvidia-*` SCCs
   (all capabilities) join the vendor exemptions. NFD creates
   `/etc/kubernetes/node-feature-discovery`, so re-initialise AIDE after.
7. **FIPS:** `gpu-operator-certified` is accepted in
   `../tests/operator-fips-accepted.txt` as a WARN. NVIDIA's FIPS builds
   need an NVIDIA AI Enterprise subscription, which MOC does not have.

### 7.1 Who tolerates the GPU taint

With `enableTaints: true`, NFD taints a node per detected card with
`nvidia.com/gpu.product:NoSchedule`. That taint is the thing keeping
ordinary work off GPU hardware, so anything that does want a GPU has to
say so. Three groups, and only one of them is anybody's to remember:

- **The compliance agents**, which must run everywhere regardless. AIDE,
  the audit collector and FileIntegrity already tolerate it from the
  charts' defaults, on every cluster. Check it rather than assume it:
  this is the precondition MOC-issues #858 exists to enforce, and a
  missing toleration means a GPU node with no file-integrity monitoring,
  which is a compliance gap that nothing will report as one.
- **Node pools the platform creates.** A pool with `hostDevices` gets the
  toleration from the `hosted-cluster` chart (oac-apps #372), so a GPU
  pool added later works without anyone remembering.
- **A tenant's own GPU workload**, which is nobody's default. A tenant
  VM or pod asking for a GPU resource carries

      tolerations:
        - key: nvidia.com/gpu.product
          operator: Exists
          effect: NoSchedule

  itself. There is no admission controller adding it: `patch-operator` is
  being removed (MOC-issues #831), and `ExtendedResourceToleration` would
  only help if the taint key were the extended resource's own name, which
  it is not. So this has to be told to tenants, not just set in a chart.
  `../vms/gpu/test-gpu-tenant-pinning.sh` asserts the contract, and its
  second case is what fails when the toleration is missing: the launcher
  stays Pending and the scheduler's only complaint is "untolerated
  taint", which reads like a capacity problem.

**GPUs cost money.** Stop a VM that is holding GPUs when it is not in
use, and remember that stopping it needs the follow-up in §8.

## 8. A GPU VM cluster

A KubeVirt hosted cluster whose workers are VMs on a GPU hypervisor
cluster (§7), as andalusia runs on compliant-dev-workload0.

- **Hub `hcp-config`:** the hypervisor under `hypervisorClusters`. The
  hub writes `<hypervisor>-kubeconfig` in `clusters` from Secrets
  Manager, which the hypervisor's PushSecret keeps current.
- **On the hypervisor:** `hypervisor-cluster.yaml` lists the VM cluster
  and its namespace; `metallb.yaml` pins its ingress address for that
  namespace only. The hypervisor's own router keeps its pool.
- **The VM cluster:** its API on the hub's pool, FIPS from the hub
  default, the VM's vCPUs, memory, disk and GPUs. No disk encryption in
  the guest: the FlashBlade encrypts at rest (CMVP #5000).
- **Back the VM with 1Gi hugepages**, reserved on the hypervisor's nodes
  at boot and set on the VM through HyperShift's
  `kubevirt-vm-jsonpatch` NodePool annotation. Without them a large VM
  with passed-through GPUs takes about 19 s to start, outlasting
  virt-handler's SyncVMI timeout, and ends up a transient libvirt domain
  whose later hot-plugs all fail (§9). With them it starts in 5 to 7 s.
- **`evictionStrategy: None`**, so draining a hypervisor node shuts the
  VM down instead of waiting on CAPK (§9). Leave `autoRepair` off, or it
  fights a VM parked with `virtctl stop`. Tested on 2026-11-25: the drain
  finished in 54 s, the VM restarted itself on the other node in about
  40 s, and the CAPI Machine stayed `Running`, so neither the by-hand VMI
  delete nor the Machine-failure clear below was needed.
- **Inside the VM cluster:** the GPU Operator in container mode
  (`sandboxWorkloads` off, NFD taints off), from the same values file
  that puts it in `compliance-gpu-clusters`.
- **Its own compliance values:** the use notice, guardrails for its
  namespaces, `nvidia-gpu-operator`, `openshift-nfd` and
  `external-secrets`, or the scan's `banner-or-login-template-set`,
  `openshift-motd-exists` and `resource-requests-quota` fail. Scan
  results land on the infra storage class, not `pure-fb-nfsv4`. Leave
  nfs-tls out: it goes only to Portworx clusters.
- **On the hypervisor, after the VM cluster arrives:** its namespace is
  new there and needs a quota (HyperShift's virt-launcher NetworkPolicy is already
  there), and HyperShift's
  `default-ingress-passthrough` route needs the route annotations, which
  the ACM policies (platform-hardening `routeAnnotations`) apply by
  themselves.
- **After every restart,** re-initialise AIDE in the VM cluster: the GPU
  driver rebuild changes files. Expect the GPUs back in about 10 minutes.
- **verify.sh on the hypervisor** would fail T-17 (billing) for the VM's
  GPUs; `GPU_CLAIM_ALLOW_NS` names the VM's namespace so they WARN
  instead.

---

## 9. Known failures, and what to do

### 9.0 Before blaming compliance

These clusters have a lot switched on, so almost any anomaly has a ready
compliance explanation. That explanation is the one nobody questions, because
it fits the symptom and agrees with what we already suspect the boundary
costs. It is also the one that has been wrong most often.

**The rule: an anomaly that *could* be compliance-caused needs a measurement
from outside the boundary before the attribution is written down.** An anomaly
alone is ordinary debugging. The conjunction is what triggers this.

The controls that get blamed: FIPS mode, the RHCOS audit rules, LUKS2 with
Tang, AIDE and file integrity, default-deny NetworkPolicies, the platform
hardening, mTLS between components, `podPidsLimit`, the egress proxy, NFS and
portworx TLS.

The non-compliant clusters are the oac-dev ones (kubeconfigs in 2.1). When the
thing in question has no counterpart there, the baseline still usually
survives one step down, in this order:

1. **Baseline the environment, not the component.** Most of the compliance
   machinery is not itself FIPS-gated: the Compliance Operator, COO and the
   file-integrity operator are ordinary operators that install anywhere. Put
   it on a non-compliant cluster. That separates "this component is buggy"
   from "this component is buggy in FIPS mode on a hardened node", which is
   the actual question. Genuinely un-baselineable things are a short list:
   the Tang disk binding, FIPS mode itself, the hardened MachineConfigs.
2. **Toggle the one control suspected**, not the whole boundary — the audit
   rules unloaded, the policy deleted.
3. **Compare across our own compliant clusters**, hub against workload0
   against andalusia. This cannot tell you whether compliance is the cause,
   but it cheaply isolates whether it is *this* cluster, which is often what
   you actually wanted to know.

If none is possible, write that down and name what it leaves unproven: "no
baseline available, this exists only inside the boundary, so the attribution
to FIPS is unverified." An unverified attribution that says so is fine. A
confident one that was never tested is what this section exists to prevent.

**Two worked examples.**

MOC-issues #845, the ACS console reporting its database unavailable. A
database that stops answering, on a FIPS cluster, on NFS, with Postgres: there
were two ready compliance explanations and a week went into the storage one.
Neither was right. `central-db`'s readiness probe was queueing behind a burst
of ~900 connections a minute that Central opens to its own database, at :50
to :55 of every minute. What identified it was not a baseline but the
periodicity — compliance controls do not arrive on a schedule. Worth keeping
for that: *when a symptom has a clock, stop looking at infrastructure.*

MOC-issues #745, the cost of the audit rules, is the pattern done right. It
measured syscall cost with the 224 rules loaded and without: `getppid` 0.94 ->
2.8 us. The comparison is the finding rather than a promise, and it took one
afternoon.

### 9.1 The table

| Symptom | Cause | Fix |
|---|---|---|
| A node sits at "Please enter passphrase for disk root", the console repeating "clevis-luks-askpass: Error communicating with server" | The storage network's DHCP gave a default route that won in early boot; Tang is reachable only from the cluster network | Remove the gateway from that VLAN's DHCP (2.8). If it recurs, check `ip route` on a running node shows one default route, via `br-ex`, then power-cycle the stuck node |
| A node is up and pings but never registers; no CSRs; `etcd-disk.service` or `lvms-disk.service` failed with "Error communicating with server" | On first boot the unit unlocked its disk while ovs-configuration was moving the address onto `br-ex` | Fixed in oac-infra [#38](https://github.com/CCI-MOC/oac-infra/pull/38). On an older ISO: `ssh core@<node>`, `sudo systemctl restart etcd-disk` (or `lvms-disk`), `sudo systemctl start kubelet` |
| A node never boots the agent ISO | Secure Boot on | Turn it off in the BIOS (4.1) |
| `agent create image` fails: "could not decode YAML for openshift/._98-...: control characters are not allowed" | macOS `tar` added AppleDouble files | Delete `._*` in `work`, rebuild; tar with `COPYFILE_DISABLE=1`. The FIPS build host avoids this |
| moc-aws apply fails: "Please check .well-known/openid-configuration" | The OIDC documents were not uploaded yet | Upload (4.5 or 6.4), re-run the apply |
| AWS rejects the cluster's tokens after a rebuild | `setup-oidc.sh` without `-f` kept the old cluster's keys in S3 | Run it again with `-f` |
| A hosted KubeVirt node replacement stalls: the NodePool never drains the old node, the new VM sits at "DataVolume import in progress"; the HyperShift operator or CAPK logs a rejected `KubevirtMachine` status patch | On a hub with MCE 5.0, the CAPI KubeVirt provider patches `status.conditions` with empty messages for healthy conditions, and the CRD the HyperShift operator applies requires `message` of at least 1 character. The hub's `kubevirtmachines.infrastructure.cluster.x-k8s.io` CRD has had `minLength` removed from `status.conditions.message` by hand since 2026-12-12 (compliant-dev-infra); it is not in git and the operator may put it back | Remove `minLength` from that field of the CRD again (`oc edit crd`), and check it first on any hub that goes to MCE 5.0 before replacing a hosted node. The provider is the hub's, not the hosted cluster's, so 4.22 hosted clusters are affected too. Watch for a Red Hat fix, then drop the edit |
| A hosted cluster rebuilt under the same name: `router-default` stays `<pending>`, `ingress` Degraded, `AllocationFailed: no available IPs` on the infra cluster | The old cluster's router LoadBalancer Service in `clusters-<name>` on the infra cluster still holds the only IP in the `<name>-ingress` MetalLB pool | Delete the old Service (the one older than the cluster), then restart the `kubevirt-cloud-controller-manager` pods in `clusters-<name>` on the hub if the new Service stays `<pending>`; add this to the teardown |
| A rebuilt cluster's `namespace-guardrails-app` fails "namespaces open-cluster-management-addon-observability not found", cert-manager cannot reach Let's Encrypt (default-deny without `allow-egress-acme-dns01`), the ingress certificate is never issued | Circular: the namespace comes from ACM's observability add-on, which waits for the `openshiftVersion` label, which needs the cluster version Available, which needs ingress and its certificate | `oc create ns open-cluster-management-addon-observability` in the new cluster (ACM adopts it), then start a new sync of the app: `oc -n openshift-gitops patch applications.argoproj.io <name>-namespace-guardrails-app --type merge -p '{"operation":{"initiatedBy":{"username":"manual"},"sync":{"prune":true}}}'` (automated retries stop after five) |
| A rebuilt cluster's SecuredCluster is `Irreconcilable`, "tainted resource" | The operator checks the edit/admin ClusterRoles on creation (4.11a); and Central has no entry for the cluster (deleted at teardown) | 4.11a recovery, plus a CRS in `stackrox/cluster-registration-secret` made by `roxctl central crs generate <name> --max-clusters 1 --valid-for 24h` before the SecuredCluster is recreated |
| An Argo app keeps failing with an error your fix already removed | Argo retries a failed sync at the commit it started with (five times, about 15 minutes) | Wait for the retries to end, or terminate the operation |
| New volumes fail; tlshd logs "Certificate signer not found" | tlshd reads its CA only at startup | `oc -n nfs-tls rollout restart daemonset/tlshd` |
| Every S3 request returns 503, proxy health checks pass | HAProxy verified the FlashBlade's certificate against the client's Host header | Fixed in oac-apps [#174](https://github.com/CCI-MOC/oac-apps/pull/174). The realm certificate must also be a CA (2.6) |
| Loki discards hosted audit lines | The application tenant's line size and rate limits | `loki.tenantLimits` in the hub's audit-logging values (already set) |
| A backup CronJob's Job fails with `copy hash <x> != <y>` | The snapshot is streamed out of the etcd pod with `oc exec cat`, and the copy arrived corrupt. The hash check is refusing a bad backup, which is correct. It gets likelier as the snapshot grows, and `backoffLimit` is 3, so a day's backup can be lost silently (MOC-issues #833) | Run one by hand: `oc create job -n etcd-backup --from=cronjob/etcd-backup-<cluster> etcd-backup-<cluster>-manual-<stamp>`. **Name it with the CronJob's name as the prefix**, or `verify.sh` T-14 will not count it and will keep reporting that backups have stopped while a good one sits on the volume |
| A hosted cluster's API returns 500, "failing health checks: etcd"; etcd logs "took too long" | etcd's WAL file creation blocked on a stale NFS lock on the FlashBlade | Delete the stale `member/wal/*.tmp` file in etcd-0, then delete the etcd-0 pod. Hosted etcd belongs on LVM Storage (4.13), not NFS |
| Masters go NotReady in turn, etcd restarts | Not established. Seen only on nist-dev-infra's 4-socket Broadwell FC830s, where etcd passed its 4,096-thread limit under TLS handshake bursts. Attributed to FIPS and large core count, neither proven (MOC-issues #870) | Try `nr_cpus=40` (nist-dev-infra/nr-cpus-machineconfig.yaml), on its own and not with USBGuard, so the result is readable. It mitigated rather than fixed: spells went from hourly to a few a day. Not worth doing pre-emptively on a healthy cluster |
| A kube-apiserver rollout stops: `installer-N` Pending on one master, the node `Unknown` | That master's kubelet froze at the moment its own API server switched revision; etcd on it stayed healthy | A graceful shutdown hangs on a node in this state. Check the other two masters' etcd members are healthy, then power-cycle it from its iDRAC (`racadm serveraction powercycle`). Back in about 9 minutes |
| A hosted cluster loses its compliance namespaces | An ApplicationSet deleted its Applications when the cluster left the placement | `preserveResourcesOnDeletion: true` (already set; BUILD.md Part 2 step 3) |
| A new hosted cluster's ACM add-ons crash-loop ("dial tcp 172.33.0.1:443: i/o timeout"), cluster-proxy down, every Argo app for it Unknown | An Egress NetworkPolicy isolated the namespace before the API and DNS rule arrived; the agents lost the API server and Argo could not finish | Fixed by the API and DNS egress rule in sync wave -1 (oac-apps [#282](https://github.com/CCI-MOC/oac-apps/pull/282)). To recover a cluster already in this state, render its policies and apply them with the cluster's own kubeconfig, then restart the add-on pods |
| A new hosted cluster's guardrails app stops after the wave -1 policy; cluster-proxy cannot reach the hub (seen on se-staging-workload0) | `allow-egress-api-dns` isolated the add-on namespace to the API and DNS, and the policy that lets cluster-proxy reach the hub's apps address was a separate extra policy at wave 0; in between, Argo's tunnel dropped and it could not apply wave 0 | Put the hub's routes in the same policy with `egress.withApiAndDns` in the add-on namespace's guardrails values (oac-apps #401, merged 2026-12-11). A hand-applied NetworkPolicy is no longer needed; if one is left from before (`allow-egress-hub-apps`, no Argo tracking ID), delete it once the new rule has synced and the tunnel is up |
| A guardrails app waits at sync wave -1 and never finishes | A namespace in its guardrails values does not exist on that cluster; guardrails create policies in a namespace, not the namespace. `assisted-installer` exists only on a cluster the Assisted Installer built | Remove the entry (se-staging-workload0, oac-apps #402, merged 2026-12-11), or create the namespace first. Add it back when nodes join through Assisted |
| `openshift-samples` Degraded: "global openshift image configuration prevents the creation of imagestreams" | The allowlist has no bare `quay.io`, which the samples operator wants when `samplesRegistry` is empty | `imageConfig.samplesRegistry: registry.redhat.io` (already set) |
| A hosted cluster's audit collectors log "certificate verify failed" | The hub's apps certificate changed, and the forwarder trusted only the hub's ingress CA: for a Let's Encrypt certificate, a chain without its root | `forwarder.remote.hubIngressCA: false` in the hosted-cluster values (already set) |
| multus crash-loops (`pthread_create failed`) on a many-core node, pods stuck in ContainerCreating | Each CNI plugin starts a thread per CPU inside multus's pod; about 70 pod network requests at once pass the pod limit of 4096 processes | `podPidsLimit` for the pool (6.1.3). kubelet resets the pod's `pids.max` at each container restart, so recovering a live node means rewriting it in a loop across multus's next restart |
| A node comes up with CRI-O failing after a reinstall | `nodeip-configuration` recorded the NIC's lease before `br-ex` took over and got another | On the node: remove `/run/nodeip-configuration/*`, restart `nodeip-configuration`, then `crio` and `kubelet`. A DHCP reservation per MAC prevents it |
| Scaling a NodePool to 0 hangs on the drain | Every node going at once, each holding the last copy of pods under a disruption budget, with `nodeDrainTimeout: 0` (wait forever) | Annotate the Machines with `machine.cluster.x-k8s.io/exclude-node-draining`. The Agents then reboot into discovery by themselves |
| A KubeVirt worker's new PVCs never attach: pods in ContainerCreating with FailedAttachVolume, the volumes at `MountedToPod` on the hypervisor, virt-handler logging "transient domains do not have any persistent config" | The VM's start outlasted virt-handler's SyncVMI timeout (VFIO pinning all its memory); on the retry virt-handler saw `Scheduled` + `Shutoff`, signalled deletion, and the launcher undefined the just-started domain. libvirt then refuses persistent hot-plug | 1Gi hugepages for the VM (§8). Until then, re-define the running domain from its live XML after each start; stop/start does not help |
| A hypervisor NodePool roll stalls: the node stays cordoned, CAPK logging "no matches for kind \"KubevirtMachine\"" | The VM is not live-migratable and its eviction strategy is `External`, so CAPK handles the eviction, and seems to send its update to the infra cluster, where the kind does not exist (MOC-issues #826, fixed) | `evictionStrategy: None` (§8), which is how a GPU VM cluster is built now. On a cluster still set to `External`, delete the VMI by hand, then clear the Machine's failure below |
| A KubeVirt cluster's console and apps unreachable after its VM was stopped: the LoadBalancer address not announced, its endpoint slice on the hypervisor `ready=false` | The stop left the CAPI Machine `Failed` ("VMI has reached a permanent finalized state"), which never clears; HCCO marks the endpoint not ready. Seen with `evictionStrategy: External`; with `None` the Machine stayed `Running` through a stop (2026-11-25) | Remove the Machine's `status.failureReason` and `failureMessage` on the hub. HCCO marks the endpoint ready within seconds; if the endpoint slice is missing, restart `hosted-cluster-config-operator` in that cluster's namespace |
| AIDE Failed after a roll, a reinstall or a new operator | Expected writes: the machine-config daemon's logs, `/etc/hosts` on a fresh node, LVM Storage's archive files, the GPU Operator's CRI-O drop-in, `policy.json` and `registries.conf`, and `/etc/securetty` and `/etc/systemd/system/chrony-wait.service`, which the node-hardening MachineConfigs (`no-direct-root-logins`, `chronyd-configure-local-socket-1`) rewrite | Re-initialise the affected nodes, one at a time (4.10) |
| AIDE Failed on every hub node at once, on `keepalived.conf` and `Corefile` | A node was added or removed; the BareMetal platform re-renders both on every node from the membership | Re-initialise every node, one at a time, once the node change has settled (13.8). Not an exclusion |
| An operator looks monitored but has no metrics: ServiceMonitors present, Services with endpoints, nothing in Prometheus | The namespace carries no `openshift.io/cluster-monitoring` label, so the platform Prometheus will not read it, and the operator's ServiceMonitor uses a bearer token file, which user workload monitoring refuses. The only sign is an `InvalidConfiguration` event | `oc get events -n <ns> --field-selector reason=InvalidConfiguration`. If the chart owns the namespace, label it as `charts/metallb` now does (oac-apps#302). T-27 catches it; MOC-issues #834 |
| An alerting rule never fires and never errors | A PrometheusRule in a user namespace is evaluated by **Thanos Ruler**, not by `prometheus-user-workload`, and only Thanos Ruler can see platform metrics such as `kube_cronjob_*` through thanos-querier. A rule needing those, placed where the other evaluates it, is a silent no-op. A namespace with no cluster-monitoring label plus `openshift.io/user-monitoring=false` on the rule is read by nobody at all | Check which ruler holds it: `oc exec thanos-ruler-user-workload-0 -n openshift-user-workload-monitoring -c thanos-ruler -- curl -s localhost:10902/api/v1/rules`. T-28 checks every rule is loaded somewhere and healthy |
| A new worker is **Ready**, but the LVMCluster goes Failed: "the volume group vg0 does not exist (or was not tagged properly with @lvms)" | The worker is not in `vars.yml`'s worker list, so `lvms-disk.sh`'s hostname `case` falls through `*) exit 0` and never claims its LVM disk | Add it (13.1) and re-render `98-worker-lvms-disk`. Nothing about the node looks wrong until you look for `/dev/mapper/lvms` |
| The ACS console says "The database is currently not available", then recovers by itself a few seconds later, repeatedly | Not a fault, and not storage. Central opens about 900 connections a minute to its own database in a six-second burst at :50-:55 of every minute. The postmaster serialises accepting and forking them, each backend paying an OpenSSL initialisation under FIPS, so `central-db`'s readiness probe — `pg_isready` with `timeoutSeconds: 1` — queues behind the burst and times out. Three failures and the kubelet drops `central-db` from the Service endpoints, which is the banner. Measured p50 136 ms, p99 1204 ms, max 1613 ms (MOC-issues #845) | Nothing to do. It self-heals every time, `central-db` does not restart and no data is lost. Do not go looking at the FlashBlade: checkpoints in the same window sync in 0.003 s. The probe is not tunable — the `Central` CRD has no probe fields and the Deployment is owned by `Central/stackrox-central-services`, so a patched value is reconciled back. Confirm it is this and not something new by counting connections per second-of-minute: `oc -n stackrox logs <central-db-pod> -c central-db --since=10m \| grep 'connection received' \| sed -E 's/^[0-9-]+ [0-9]{2}:[0-9]{2}:([0-9]{2}).*/\1/' \| sort \| uniq -c` — a flat ~8/s with a spike at :50-:55 is this |
| Volumes stop attaching after a CSI controller restarts: "dial tcp \<fb-mgmt\>:443: connect: no route to host", then "No valid backend found for ArrayID" | A worker is not in `portworx.yaml`'s `nodes:`, so it has no `br-storage` NNCP. The bridge CNI plugin made an empty `br-storage` with no uplink, and the CSI pods' storage-network interface and FlashBlade management route go nowhere. A running controller hid it by serving a cached backend client | Add it (13.1), then `oc -n portworx rollout restart deploy/px-pure-csi-controller` — connectivity alone is not enough, the cached failure has to go. **Test from a storage-network pod, never from the host** (13.6): no node has that route |
| A freshly installed worker boots back into the live ISO, or loops with the firmware rewriting its boot order | `coreos-installer` creates no UEFI NVRAM entry; the `redhat` entry only appears after the installed system's first successful boot, so Lenovo's LXPM takes over. Second-hand nodes also carry previous owners' EFI entries that shadow `Hard Disk` | One-time UEFI Hard Disk boot override, then delete the stale entries with `efibootmgr -b <n> -B` (13.4) |
| The machine-config server returns HTTP 500 and zero bytes for a worker ignition | The request had no `Accept` header | `-H 'Accept: application/vnd.coreos.ignition+json; version=3.2.0'` (13.3) |
| MCO logs `Drain failed` every minute during a roll, for up to an hour | Loki's ingesters have `terminationGracePeriodSeconds: 600`; MCO waits 90 seconds per attempt and retries | Nothing. It is not stuck. The pool only degrades after about an hour |
| `VirtualMedia.EjectMedia` returns 404 on a Lenovo XCC | That firmware advertises no `Actions` on the virtual media resource at all | PATCH the resource's `Image` and `Inserted` fields directly. A real `redhat` NVRAM entry first in the boot order makes a left-behind ISO harmless |
| A Redfish log query returns the oldest entries | `$top=N` takes from the start | Use `$skip=N` to reach the tail |
| A `br-storage-<node>` NodeNetworkConfigurationPolicy stays Degraded (`FailedToConfigure`, "failed running probe 'node-readiness'") and the portworx Argo app with it; no sync clears it. Alert `NodeNetworkEnactmentStuck` | The API was unreachable while nmstate applied the policy (a hosted control plane replacement is enough). Its post-apply probe timed out, it rolled back and retried five times, then stopped for good: it does not retry a policy generation once the retries are spent | Check `oc get nns <node>`: if `br-storage` is up with its DHCP address, the failure is stale; delete the `nmstate-handler` pod on that node and the policy reports Available within a minute, with no change to the node's networking. If `br-storage` is missing, storage on that node is down; fix that first. MOC-issues [#855](https://github.com/CCI-MOC/MOC-issues/issues/855) |

```
oc patch machine.cluster.x-k8s.io -n clusters-<cluster> <machine> --subresource=status --type=json \
  -p '[{"op":"remove","path":"/status/failureReason"},{"op":"remove","path":"/status/failureMessage"}]'
```

---

## 10. How changes are made

- Every step above is a reviewed PR, except the by-hand items marked (the
  realm playbook, ACS init bundles, OIDC uploads, disk wipes).
- One commit per PR, whose message is the full description: why, and
  which clusters it changes and how. Open it with `gh pr create -f`.
- oac-apps needs two approvals. Name reviewers by topic: observability,
  Keycloak, OAuth and ACS, the FlashBlade; anyone for the rest. The
  repository's recent merges show who reviews what.
- A PR that rolls workers or reboots nodes says so, and is merged by hand
  at an agreed time, after the health check.
- **Hardware work on a hub node waits until any roll has finished,** and
  then goes one node at a time: pause the master pool, drain the node
  (`--force`, for the control-plane guard pods), do the work, uncordon,
  and wait for the hub's and the hosted clusters' etcd to be healthy
  before the next node. Two masters down at once takes the hub's API
  away, and the hosted clusters' etcd loses quorum with it.

---

## 11. Break-glass

Two different emergencies (MOC-issues #776). They need different
mechanisms, but the same rules about who may act and how it is recorded.

### 11.1 Argo CD self-heal is fighting a fix

`selfHeal: true` is set across the apps, so a change made by hand is
reverted within minutes.

1. Deny sync for the one app: `scripts/pause-app-sync.sh <app>`.
2. Make the fix.
3. Commit the same change to git, so desired state matches what is live.
4. Remove the deny window, and confirm the app syncs clean:
   `scripts/resume-app-sync.sh <app>`.

**Step 4 is the one that gets skipped.** `pause-app-sync.sh` runs `argocd proj windows add default --kind deny --schedule "* * * * *"
--duration 24h`, and a 24-hour window that starts every minute is a
permanent block, not a timed one. `scripts/resume-app-sync.sh <app>` (oac-apps
#443) removes every deny window for that one app, with the same `argocd` login
as the pause; by hand it is `argocd proj windows list default` and then
`argocd proj windows delete default <id>`, highest id first, since deleting
one renumbers the rest. A paused app reports
healthy while quietly accepting drift, which is a worse state than the one
the pause was for.

### 11.2 SSO is down and kubeadmin is gone

The credential is the admin kubeconfig, in Secrets Manager at
`cluster/<hub>/kubeadmin` (§4.3). What it is, measured on
compliant-dev-infra 2026-11-27:

| | |
|---|---|
| Kind | client certificate, not a password |
| Subject | `O = system:masters, CN = system:admin` |
| Issuer | `admin-kubeconfig-signer` |
| Expires | **2036-11-15** (compliant-dev-infra). Measured 2026-12-15: the kubeconfigs we hold for compliant-dev-workload0 and andalusia expire 2027-11-19 and 2027-12-15 |

`system:masters` bypasses authorization and a client certificate bypasses
OAuth, so **this credential cannot be revoked by disabling an SSO account,
and it does not expire on any useful horizon.** Control over it is custody
of the file plus detection of its use. Do not write a procedure that
implies it can be switched off. Invalidating it means regenerating the
client CA (KB 7144361); how, and at what cost, is MOC-issues #945.

**Invalidating it, self-managed clusters (the hub, se-core).** Red Hat's
KB 7144361 (needs a login) does it in four parts: back up the kubeconfig,
the `node-kubeconfigs` secret and the CA ConfigMaps; generate a new
`system:admin` kubeconfig with `oc`, which also creates a new signing CA and
adds it to `openshift-config/admin-kubeconfig-client-ca`; remove the old CA
from that ConfigMap, which rolls out a new control-plane revision; check that
the old kubeconfig now answers `Unauthorized`, and approve any pending node
CSRs. It warns that a mistake loses access and the cluster is reinstalled, and
its fallback is an OAuth user with `cluster-admin`, so the SSO group binding
(11.4) must exist and have been used first. Not rehearsed here: we have no
disposable self-managed cluster. The objects it edits exist on
compliant-dev-infra (checked 2026-12-15).

**Decision (2026-12-16).** Hubs and other self-managed clusters follow KB
7144361 to invalidate the initial admin credential. Hosted clusters are a
documented exception: the shared kubeconfig stays, and the control is custody
plus detection, below and in `MONITORING-PLAN.md`. The KB has not been
rehearsed (no disposable self-managed cluster), so it is tried on a test
cluster before any hub.

**The copy in Secrets Manager.** The admin kubeconfig is also kept in AWS
Secrets Manager so that it is available when a cluster is being set up
(hosted clusters: `cluster/<hub>/hostedcluster/<name>/kubeadmin`, which also
holds the etcd encryption key and the kubeadmin password in the same
object). While the copies are kept, reads of them need detection like the
Loki alerts on the clusters do. That is not built yet; the plan is in
`MONITORING-PLAN.md` §4b.

**Hosted clusters: the KB does not apply, and the shared kubeconfig cannot
be invalidated.** A hosted cluster has none of those objects. Its admin
kubeconfig is signed by `system-admin-signer`, a secret in the hosted control
plane namespace on the hub, and nothing found revokes that signer. What can
be revoked is HyperShift's own break-glass credential, which has separate
signers (`customer-system-admin-signer`, `sre-system-admin-signer`, about
seven days) and an API on the hub. Rehearsed on andalusia 2026-12-15
(MOC-issues #945). Run on the hub, with `<c>` the cluster name:

```
openssl genrsa -out key.pem 2048
openssl req -new -key key.pem -out req.csr \
  -subj "/CN=system:customer-break-glass:<who>/O=system:masters"
```

Then a CertificateSigningRequest with `signerName:
hypershift.openshift.io/clusters-<c>.customer-break-glass`, `usages: [client
auth]`, `expirationSeconds: 86400` and `request:` the base64 of `req.csr`,
and, in `clusters-<c>`, a `CertificateSigningRequestApproval`
(`certificates.hypershift.openshift.io/v1alpha1`) with the same name as the
CSR. The certificate is in the CSR's `status.certificate` within seconds. The
CommonName must start with `system:customer-break-glass:` or the CSR fails
with `SignerValidationFailure`; the name is what the audit log shows.
Build a kubeconfig from the cluster's server and CA and the new key and
certificate. To revoke every credential from that signer:

```
apiVersion: certificates.hypershift.openshift.io/v1alpha1
kind: CertificateRevocationRequest
metadata: {name: <name>, namespace: clusters-<c>}
spec: {signerClass: customer-break-glass}
```

Done when it reports `PreviousCertificatesRevoked=True`: about three minutes
on andalusia, and until then the old credential still works. After that it
answers `Unauthorized`. The shared kubeconfig and the cluster were
untouched. Revocation is per signer class, so it ends every break-glass
credential at once, and it does not touch `system-admin-signer`.

**What this protects, and what it does not (checked 2026-12-16).** On a
hosted cluster the hub is the trust boundary. In `clusters-<c>` the secrets
`system-admin-signer` (with `ca.key`) and `customer-system-admin-signer`
(with `tls.key`) hold the signing keys, and `admin-kubeconfig` is the shared
credential. Reading secrets there is granted by 119 ClusterRoles (`admin`,
`edit`, and the roles of cert-manager, external-secrets, hive, hypershift,
ACM, MCE, loki, metallb and the compliance operator), plus `system:masters`
and Argo CD's application controller. RBAC only adds access, and admission
does not see GET requests, so reads of those secrets cannot be narrowed in
any practical way. Anyone who can read them can sign a new admin certificate
from `system-admin-signer` (not tried), so deleting `admin-kubeconfig`
would not remove the ability, and a copy already taken stays valid until the
certificate expires. Deleting both hub copies of the kubeconfig on andalusia
(2026-12-16) brought both back within 10 seconds with identical contents, and
the control-plane components use that identity continuously (about 5,700
requests an hour), so it cannot be discarded. The break-glass credential is therefore for accountable,
revocable, named human access (11.3). It is not a defence against someone
with secret read on the hub. The controls that remain are who holds that
access, and detection: the hub audit profile `WriteRequestBodies` logs each
read of these secrets. Alerts on reads by anyone outside the expected readers,
and on break-glass requests and revocations, are written (oac-apps
`charts/audit-logging`, MOC-issues #947) but not yet deployed or seen firing;
`verify.sh` T-37 checks that they load.

**The copy in Secrets Manager is pushed by the chart.** oac-apps
`charts/hosted-cluster` has a PushSecret (`<name>-admin-credentials`, on by
default, `pushSecrets.kubeadmin_kubeconfig.enabled`) that writes the admin
kubeconfig to `cluster/<hub>/hostedcluster/<name>/kubeadmin`, property
`adminKubeconfig`, hourly. A second PushSecret writes `etcdEncryptionKey` to
the same Secrets Manager object. Turning the first off is a values change per
cluster; its `deletionPolicy` is `None`, so the existing value stays until
someone deletes that one property by hand (not the whole secret, which also
holds the etcd key). Whether anything outside these repos reads the hosted
copies was not checked: the Secrets Manager listing needs a login that had
expired.

### 11.3 Recording, which needs nothing new

`ClusterLogForwarder openshift-logging/audit` already forwards `audit` and
`hosted-api-audit` to the hub's LokiStack, and every call made with that
kubeconfig appears as user `system:admin`. So break-glass use is
queryable after the fact. Required either way: an issue opened before the
work, or immediately after, naming who acted, what changed and why, with
the time window so the audit record can be matched to it.

### 11.4 Removing kubeadmin, in the order that matters

Deleting the `kubeadmin` secret cannot be undone, so the SSO path is
proven first. State on compliant-dev-infra as of 2026-11-27:

| Step | State |
|---|---|
| `mocsso` OpenID identity provider | configured |
| An OpenShift group filled from the claim | `open-accelerator-admins`, 3 members |
| That group bound to `cluster-admin` | **missing**; only `system:masters` and `system:admin` hold it |
| `kubeadmin` secret in `kube-system` | still present |

So what is left is one binding, which is what the `cluster-admins` chart
does (fork branch `cluster-admins-chart`, no PR yet). Name a group that
exists for this cluster alone rather than reusing
`open-accelerator-admins`, which spans clusters; the input belongs in
`moc-keycloak moc_groups.tf`. Then, in order: confirm the group fills at
login, bind it, have a real person administer the cluster through SSO,
confirm the admin kubeconfig is in Secrets Manager and restorable, and
only then delete the secret (MOC-issues #755).

---

## 12. Measuring a namespace's traffic with ACS

Before writing a NetworkPolicy for a namespace, measure it. Both halves of
this were learned the hard way on 2026-11-27 (MOC-issues #756).

Central's API needs no new credential; the admin password is in the cluster:

```sh
PW=$(oc get secret central-htpasswd -n stackrox -o jsonpath='{.data.password}' | base64 -d)
H=$(oc get route central -n stackrox -o jsonpath='{.spec.host}')
curl -sk -u "admin:$PW" "https://$H/v1/clusters"          # cluster ids
```

**Ingress can often be derived without ACS at all.** Inbound to a namespace
comes from the API server calling a webhook or aggregated API, from platform
monitoring scraping it, from the router serving a Route, or from another
pod. The first three are enumerable from ValidatingWebhookConfigurations,
APIServices, ServiceMonitors and Routes. Two traps: the ports are **pod**
ports, because a Service's named targetPort resolves against the container
port; and **kubelet probes are not subject to NetworkPolicy**, so a
`livenessProbe` port needs no rule. On this hub's
`open-cluster-management-agent-addon` the only unexplained inbound turned
out to be probes on 8000 and 8888, and the answer was to allow nothing.

**The generator fills the gap, for ingress only:**

```sh
curl -sk -u "admin:$PW" -G "https://$H/v1/networkpolicies/generate/<clusterId>" \
  --data-urlencode "query=Namespace:<ns>" \
  --data-urlencode "deleteExisting=NONE"
```

The YAML is at `.modification.applyYaml`. Read it, do not apply it:

- It emits `policyTypes: [Ingress]` and no egress at all.
- Its rules carry `from` but **no ports**, so they are broader than needed.
- **`ingress: - {}` means allow-all**, not "nothing needed". It is ACS
  saying it saw inbound it could not attribute, which is a prompt to go
  look, not a policy to ship.
- It names client pods individually, including labels that move. On
  `object-storage-proxy` it named Thanos store shards by
  `store.observatorium.io/shard`, which change on a rescale; the two client
  namespaces scoped to the right ports is the more durable rule.

**Egress has to come from the flow data:**

```sh
curl -sk -u "admin:$PW" -G "https://$H/v1/networkgraph/cluster/<clusterId>" \
  --data-urlencode "since=$(date -u -v-7d +%Y-%m-%dT%H:%M:%SZ)" \
  --data-urlencode "includePorts=true"
```

Each node has `outEdges` keyed by the index of the destination node, so a
namespace's egress is its deployments' outEdges resolved against the node
list. `INTERNAL_ENTITIES` is an in-cluster destination ACS cannot attribute
to a deployment; on port 443 that is the API server, which `apiAndDns`
covers, but **it is not always the API server** --- on
`object-storage-proxy` the same bucket on 80 and 443 was the FlashBlade, and
`apiAndDns` would not have covered it. Ignore inbound edges on ephemeral
high ports; those are artifacts of unattributed flows, not listeners.

### After the policy lands, read the Prometheus target list

A default-deny breaks monitoring quietly, and monitoring is the one client
no namespace's own logs will tell you about. **A blocked scrape times out
rather than being refused**, so Prometheus reports `context deadline
exceeded`, which reads like a slow endpoint. The pods stay Running, nothing
restarts, nothing goes unready, and only the metrics stop. Two faults on
2026-11-30 were found this way and no other way (oac-apps #310):

```sh
for p in openshift-monitoring:prometheus-k8s-0 \
         openshift-user-workload-monitoring:prometheus-user-workload-0; do
  oc -n "${p%%:*}" exec -c prometheus "${p##*:}" -- \
    sh -c 'curl -s http://localhost:9090/api/v1/targets?state=any' |
    python3 -c 'import json,sys
d=json.load(sys.stdin)["data"]["activeTargets"]
bad=[t for t in d if t["health"]!="up"]
print(f"{len(d)-len(bad)}/{len(d)} up")
[print(" ", t["labels"].get("namespace"), t["scrapeUrl"], t["lastError"][:60]) for t in bad]'
done
```

Check **both** stacks. A namespace outside `openshift-*` is scraped by
user-workload Prometheus, not the platform one, so a rule written for
`openshift-monitoring` by name allows a namespace that never calls. Select
on `network.openshift.io/policy-group=monitoring`, which both monitoring
namespaces carry, and one rule covers both.

Two readings make the diagnosis quick. **Every pod-network target down and
every hostNetwork one up** in the same namespace is a namespace policy, not
a broken endpoint --- OVN-Kubernetes attributes hostNetwork pods to the
host-network group, so no namespace policy applies to them. And **401
Unauthorized is not a policy problem**: the scrape arrived and was rejected
on credentials.

The converse also bites: turning a scrape *on* can expose a default-deny
that was always there. Labelling a namespace
`openshift.io/cluster-monitoring` so the platform Prometheus reads its
ServiceMonitor does nothing if the namespace's default-deny has no
monitoring allow. Change both in the same commit.

---

## 13. Day two: replacing a hub worker

*Written from the 2026-12-02 replacement of three PowerEdge FC430s with
three Lenovo SD530s on `compliant-dev-infra`. The FC430s kept dropping
out, so the order was: bring the new workers in first, confirm them, and
only then retire the old ones.*

Day one builds workers from agent install media (4.2), which makes one
ISO for the whole cluster. Adding a worker to a hub that already exists
is a different job: there is no new ISO, the new node has to be named in
three places before it boots, and two of those three fail silently if it
is not.

### 13.1 The three lists that have to name the node

Do these first, because two of them decide whether the node works at
all, and both failures look like success.

| Where | What it does | What a missing entry looks like |
|---|---|---|
| `hub-images/group_vars/<hub>/vars.yml` (oac-infra) | `hostname`, `ip`, `mac`, `install_drive_serial`, `lvms_drive_wwn`. Renders the `98-worker-lvms-disk` MachineConfig | `lvms-disk.sh` matches on hostname and ends `*) exit 0`, so the node joins **Ready**, never gets `/dev/mapper/lvms`, and the LVMCluster goes **Failed**: "the volume group vg0 does not exist (or was not tagged properly with @lvms)" |
| `values/<hub>/local-cluster/portworx.yaml` (oac-apps) `nodes:` | Renders the node's `br-storage` NNCP (4.6) | The bridge CNI plugin creates `br-storage` itself, with no port and no address. CSI pods still get a storage-network address and the FlashBlade management route, and reach nothing. **Invisible until a CSI controller restarts**, because a running one serves a cached backend client |
| `docs/hardware-and-network-configuration.md` (oac-infra) | The record: BMC address, VLANs, purpose | Nothing breaks; the next person guesses |

Two details that cost time:

**Quote the WWN.** Unquoted, `0x500a07512934b9a5` parses as an integer
and renders back in decimal.

**Read the storage interface name off the node; do not assume it.** It
is not the same on every machine, or even within a batch. The FC430s
used the onboard `eno2`; on the SD530s the onboard NICs are down and the
storage VLAN is on a Mellanox port, `ens5f1np1` on two of them and
`ens6f1np1` on the third, which sits in a different slot.

```
KUBECONFIG=$HUB oc get nns <node> -o json | jq -r \
  '.status.currentState.interfaces[] | select(.type=="ethernet") |
   "\(.name) \(.state) \([.ipv4.address[]?.ip] | join(","))"'
```

The storage interface is the one holding an address in the storage
subnet. There is no NNCP yet, so it got that address from the default
NetworkManager profile.

### 13.2 Wipe the disks, with a record

Before anything is installed, and whenever hardware is reused (800-171
3.8.3, BUILD.md Part 2 §5): boot the wipe image (oac-infra `wipe/`, #68),
which overwrites every disk with zeros (NIST 800-88 Clear), reads each one
back and prints a `RECORD` line per disk with the result. Keep the lines.
Turn a hardware RAID off first (above), or only its virtual disk is
wiped. Tried on U19-N02 (2026-12-17): both 447 GiB disks read back as
all zeros, about 21 minutes each when run together.

Take the `RECORD` lines from the console as it finishes: the screen blanks
when idle (tap Shift), and a console opened on the wrong BMC address is
black too. If they are lost, boot the image again, type any letter at the
prompt to reach a shell without wiping, and read each disk back:

```
for d in sda sdb; do ( n=$(dd if=/dev/$d bs=4M 2>/dev/null | tr -d '\000' | wc -c); echo "$d nonzero_bytes=$n" ) & done; wait
```

`0` for every disk is the record. The shell has no `/usr/sbin` on its
PATH, so `ip` and `basename` are not found; use `/sys/class/net`.

### 13.3 Install: the UPI path, not `oc adm node-image`

`oc adm node-image create` has no precedent on these clusters and failed
twice here, ending mid-`oc adm release info` with "error while parsing
the report: unexpected end of JSON input". Default-deny was ruled out.
Do not reach for it under time pressure. The proven path is the one that
added bare-metal workers before that command existed.

Fetch the worker ignition from the machine-config server. **The `Accept`
header is not optional** — without it the endpoint returns HTTP 500 and
zero bytes:

```
curl -k -H 'Accept: application/vnd.coreos.ignition+json; version=3.2.0' \
  https://<api-vip>:22623/config/worker -o worker.ign
```

Then inject the hostname. `coreos-installer` has no hostname flag, and
the storage and cluster DHCP give out addresses but not names. The
hostname is both the Kubernetes node name and the string
`lvms-disk.sh` matches on, so without it the node joins under a DHCP
name and silently misses its LVM disk:

```json
{"path":"/etc/hostname","mode":420,"overwrite":true,
 "contents":{"source":"data:,<hostname>%0A"}}
```

Install to a stable device path:

```
coreos-installer install --ignition-file worker.ign \
  /dev/disk/by-id/wwn-0x<install-disk>
```

**Never `/dev/sdX`.** The names shift between the live environment and
the installed system, and bay order is not the same on every chassis: on
one of these nodes the install disk was `/dev/sda` in the live ISO and
`/dev/sdb` afterwards, and a third node's bays were reversed relative to
the other two. The same instability will mislead you on a *read*: a disk
that looks blank may be the other one.

Root LUKS is reprovisioned on first boot from the ignition's
`storage.luks` with `wipeVolume: true`, so root grows from its installed
size to the whole disk and becomes `crypto_LUKS`.

### 13.4 The first boot will not boot, and that is expected

`coreos-installer` **creates no UEFI NVRAM entry.** The `redhat` entry
appears only on the installed system's first successful boot, so until
then the firmware has nothing to boot. On Lenovo, LXPM (XClarity
Provisioning Manager) takes over, rewrites the boot order and
soft-resets, and the node appears to hang or loop.

Boot it once with a one-time UEFI "Hard Disk" override. After that first
boot the `redhat` entry exists and the node boots on its own.

Second-hand hardware also carries **stale EFI entries from previous
owners** that sort ahead of `Hard Disk` and shadow it — here, a
`Red Hat Enterprise Linux` and an `ironic1` entry. Delete them with
`efibootmgr -b <n> -B` once the node is up.

`compliance/tools/bmc-node.sh --bmc <ip> --serial <serial> boot-disk-once` sets the one-time
override and `boot-clear` cancels it; `status` only reads. Each action reads the
BMC's `HostName` and serial first and refuses unless they are the node you
named (`--serial` on a Lenovo XCC, whose HostName is `XCC-<type>-<serial>`; `--node`
on a BMC that reports the node's name). The
password comes from `BMC_PASS` or `--pass-file`/`--pass-line`, never the
command line, and `~/bmcpw.txt`-style `label: password` lines work. `status` was run
on a real XCC (compliant-dev spare U19-N01: On, Health OK). The set, clear and
power-off actions have been tried only against a fake Redfish.

### 13.5 Approve the CSRs by hand

A UPI worker has no `Machine` object, so `machine-approver` will not
auto-approve it. Expect two CSRs per node, requestor
`system:serviceaccount:openshift-machine-config-operator:node-bootstrapper`,
subject `CN = system:node:<hostname>`. Read them before approving.

`compliance/tools/approve-node-csrs.sh <node>...` does it: with `KUBECONFIG` set it lists
the pending CSRs and says which it would approve. It approves a CSR only for a
node you named, only from the expected signer and requestor, and only when the
request itself says `CN=system:node:<node>`, `O=system:nodes` (a serving
request may carry no other name than the node's hostname and InternalIP).
Everything else is listed and left. `--apply` approves; `--apply --wait` loops
until the named nodes are Ready, which catches the serving CSR that only
appears after the first is approved.

### 13.6 Ready is not done: check what is silently absent

A day-two worker can be `Ready` and still be wrong in ways nothing
reports. Check all five:

```
# 1. both disks LUKS2 and Tang-bound
ssh core@<node> sudo cryptsetup luksDump /dev/disk/by-id/wwn-0x<disk> | \
  grep -E 'Version|cipher|Tokens|clevis'
# 2. the LVM disk exists and vg0 is there
ssh core@<node> 'ls -l /dev/mapper/lvms; systemctl is-active lvms-disk; sudo vgs'
# 3. exactly one default route, via br-ex
ssh core@<node> ip route show default
# 4. br-storage has the uplink as a port AND an address
KUBECONFIG=$HUB oc get nns <node> -o json | jq '.status.currentState.interfaces[] |
  select(.name=="br-storage" and .type=="linux-bridge") |
  {ports: [.bridge.port[].name], addrs: [.ipv4.address[]?.ip]}'
# 5. the FlashBlade management endpoint, from a storage-network pod
```

Check 4 is the one that is easy to get wrong: an empty `br-storage` is
`state: up` and looks fine. It needs the physical interface in its port
list, not only veths.

Check 5 **cannot be done from the host.** The route to the FlashBlade's
management address lives in the `storage-network`
NetworkAttachmentDefinition's IPAM, so only pods attached to that NAD
have it; on every node, host-level `ip route get` sends it out the
default gateway and `curl` fails. Testing from the host tells you
nothing. Run a throwaway pod in the `portworx` namespace with
`k8s.v1.cni.cncf.io/networks: storage-network` — Multus namespace
isolation refuses a cross-namespace reference, and the `portworx`
namespace has a pod quota, so copy the NAD into a scratch namespace if
the quota is full.

**Two more things the 2026-12-18 test on U19-N02 found, both silent:**

- **The `98-worker-lvms-disk` MachineConfig is not re-rendered by merging
  `vars.yml`.** The node joins and is `Ready` with its LVM disk blank,
  because `lvms-disk.sh` has no line for its hostname. Render the template
  from `vars.yml`, diff it against `oc get mc 98-worker-lvms-disk`, apply
  it, and expect the whole worker pool to roll, one node at a time.
  `KUBECONFIG=$HUB oac-infra/hub-images/render-lvms-disk-mc.py <hub>` does
  the render and diff, and `--apply` applies it. The
  diff should be only the node lines you changed (and any Tang pins that
  `vars.yml` has gained since). The change only runs when a disk is first
  set up, so existing workers are unaffected by it.
- **A worker reboot whose DHCP lease changed fails once.** CRI-O binds its
  stream address to the old IP and exits (`listen tcp 10.20.18.114:0: bind:
  cannot assign requested address`), so the kubelet never starts and the
  node stays `NotReady` with its console showing `Failed to start
  Container Runtime Interface for OCI`. A plain restart fixes it (a second
  boot reads the new address). Both new addresses then need a serving CSR
  approved (`approve-node-csrs.sh --apply <node>`), and until it is, `oc
  debug` fails with a certificate "valid for <old ip>". `vars.yml`'s `ip:`
  for a worker is only the lease it had at install.

### 13.7 Retiring the old workers, in this order

`compliance/tools/retire-workers.sh plan <node>...` is read-only and says whether the
retirement can start: it counts the workers that stay against each hosted
cluster's etcd members, names what is pinned to the outgoing nodes, and fails
on a pool that is updating. The steps below are its `cordon`, `move-etcd`,
`drain` and `delete-node` (each with `--apply`, each refusing if the step
before it is not done); power-off is `compliance/tools/bmc-node.sh ... poweroff`. Name
every outgoing node on every step. On compliant-dev-infra it says a worker
cannot go yet: three hosted-etcd members need three workers and two would
stay, so add the replacement first.

Only after every check in 13.6 passes on every new node.

**1. Move hosted etcd first.** Each hosted cluster keeps one etcd member
per worker on local `lvms-vg0`, and a local PV is pinned to its node, so
a member cannot migrate on its own.

**Cordon all the outgoing workers before touching any member**, or a
recreated member schedules straight back onto one.

Then, one member at a time: delete the PVC with `--wait=false`, then
delete the pod. HyperShift's `reset-member` init container sees an empty
data directory, removes the stale member and re-adds this one, which
resyncs from the surviving two. Confirm `endpoint health --cluster` is
3/3 and the raft indexes match before the next one. Six members across
two hosted clusters took 20 to 210 seconds each.

The anti-affinity is `requiredDuringScheduling` on
`kubernetes.io/hostname`, one member per host per hosted cluster, so
there must be at least as many schedulable workers as members.

**2. Drain.** Nothing special, but expect `Drain failed` in the MCO log
every minute if Loki is on the node: its ingesters have
`terminationGracePeriodSeconds: 600` and MCO waits 90 seconds per
attempt. That is not a stuck drain. MCO only degrades the pool after
about an hour.

**3. Power off, *then* delete the node object.** In this order. If you
delete a `Node` while its kubelet is still running, the kubelet
re-registers and the node comes back — **uncordoned**, undoing the
drain. Power off at the BMC, wait for `NotReady`, then
`oc delete node`.

```
curl -sk -u root:<pw> -X POST -H 'Content-Type: application/json' \
  -d '{"ResetType":"GracefulShutdown"}' \
  https://<bmc>/redfish/v1/Systems/System.Embedded.1/Actions/ComputerSystem.Reset
```

Confirm `PowerState: Off` before deleting. These took about 40 seconds.
Read `HostName` from the same endpoint first and check it against the
node you mean to remove.

**4. Remove the node from the two lists** that 13.1 added it to, one PR
each. Until that merges the cluster carries NNCPs describing hardware it
no longer has.

### 13.8 What else moves while this happens

Both API server operators roll once per topology change — a node added,
a node deleted. `openshift-apiserver` and `openshift-oauth-apiserver`
use `maxSurge: 0, maxUnavailable: 1` with one replica per master, so
each new pod waits for its predecessor to finish a slow graceful
shutdown. `Progressing=True` for two to four minutes per roll, with
`Available=True` and `Degraded=False` throughout, is the normal shape.
Three node changes means three rolls.

**AIDE fails on every node, not only the new ones.** On this BareMetal
platform the keepalived and CoreDNS static pods render
`/etc/keepalived/keepalived.conf` and `/etc/coredns/Corefile` from the
cluster's membership, so each node added or removed rewrites both on
every node. This is an intended change: once the last node change has
settled, re-initialise AIDE on every node, one at a time (4.10). Do not
exclude the two files. They decide where a node sends DNS and which
address it holds, which is what file integrity is there to watch, and
they change only when the nodes do (MOC-issues #879). On compliant-dev-infra
they last changed on 2026-12-03, after the worker replacement.

## 14. Still open

- **TODO:** which of the manual steps above could be automatic, and in
  what order to try them on the dev rebuild: [RUNBOOK-AUTOMATION.md](RUNBOOK-AUTOMATION.md).
- **TODO:** disk encryption on the hub is done with Tang, but a more
  reliable home for the Tang server, and a DNS name for it so a later
  move is only a key copy (MOC-issues #810). Every node needs Tang at
  every boot.
- **TODO:** a central audit and alert destination (P9). Concretely, as of
  2026-11-26 the hub's Alertmanager has three receivers - `Default`,
  `Watchdog` and `Critical` - and **all three are empty**, so every alert
  fires and notifies nobody. That includes file integrity (T-16) and the
  etcd-backup staleness rule added for MOC-issues #833. Alerts are visible
  in the console and in ACM observability and nowhere else. T-26 checks
  this, so it turns green on its own once a receiver exists.
- **TODO:** monitoring that operators ship is collected nowhere on six
  namespaces until oac-apps#302 merges, because they write platform-intent
  ServiceMonitors - bearer
  token file, platform certificate paths - into namespaces carrying no
  `openshift.io/cluster-monitoring` label. The platform Prometheus will not
  read those namespaces and user workload monitoring refuses a
  ServiceMonitor that reads the filesystem, so the monitors are rejected and
  nothing says so but an event. Affects `metallb-system` (fixed by
  `metallb-system`, `external-dns-operator`, `openshift-storage`,
  `openshift-nfd`, `patch-operator` (moot, being removed) and
  `openshift-cluster-observability-operator`, whose own PrometheusRule is
  loaded by no ruler at all. Three of the six are `openshift-*` namespaces,
  so this is not only our charts - but we do own all six through charts, so
  oac-apps#302 fixes the lot by giving `operator-library.namespace` labels.
  MOC-issues #834; T-27 and T-28 check both halves.
- **TODO:** the ACS init bundle is still applied by hand for the hub and
  for every hosted cluster (4.11, 6.5); delivering it through the secret
  store is MOC-issues #830, and it can only be tested while onboarding a
  cluster Central has not seen before.
- **TODO:** NetworkPolicies for the hub's namespaces, for production
  (4.14).
- **TODO:** a decision on each operator without a FIPS claim; a hub runs
  several (tests/operator-fips-inventory.md).
- **TODO:** a walk-through by someone who has not built a hub before, and
  fixes for whatever is unclear.
- **Open, andalusia (2026-12-15):** `verify.sh` T-27 fails for
  `openshift-cluster-observability-operator/observability-operator`: no
  Prometheus target. Prometheus is refused permission to list services and
  endpoints in that namespace because the `prometheus-k8s` Role and RoleBinding
  are missing. On compliant-dev-workload0 the observability operator creates
  them (owner: its own Service, applied 2026-12-15 22:12, with no restart
  of its pod); on the rebuilt andalusia it has not, and restarting the
  operator did not help. Same operator version (1.5.6). Not fixed by hand,
  because the operator owns the objects. Recheck on 2026-12-16; if still
  missing, find what makes the operator create them.
