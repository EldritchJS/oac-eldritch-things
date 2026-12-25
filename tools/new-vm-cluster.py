#!/usr/bin/env python3
"""Write the oac-apps files for a VM-backed hosted cluster.

A VM-backed hosted cluster has its control plane on a hub and its workers as
KubeVirt VMs on a hypervisor cluster (andalusia, lawnmower). This writes the
files STEPS-VM-HOSTED-CLUSTER.md steps 3 to 6 say to write by hand, into an
oac-apps checkout, and checks them. It does not touch a cluster unless a
kubeconfig is given, and then it only reads.

  tools/new-vm-cluster.py --apps ~/oat/oac-apps-x --hub se-prod-hub \\
      --hypervisor se-staging-workload0 --name lawnmower \\
      --api-ip 10.20.33.15 --ingress-ip 10.20.37.200 \\
      [--hub-kubeconfig F] [--hyp-kubeconfig F] [--apply]

Without --apply it prints what it would write and changes nothing. The
per-cluster values are copied from a sibling hosted cluster on the same hub
(--sibling, default the hypervisor), so the domain and role-ARN patterns are
the hub's own.
"""
import argparse
import ipaddress
import json
import re
import subprocess
import sys
from pathlib import Path

CPU_POOL_COMMENT = """    # No nodeSelector unless the hypervisor's workers carry a label that tells
    # general workers from GPU ones (andalusia pins to
    # massopen.cloud/general-purpose). Check: oc get nodes --show-labels.
    #
    # evictionStrategy None: with HyperShift's External strategy a drain of
    # the hypervisor waits on CAPK, which fails from a separate infra cluster
    # (MOC-issues #826). None lets the drain stop the VM so KubeVirt restarts
    # it on the other node.
"""


def die(msg):
    sys.exit(f"error: {msg}")


def read(p):
    return Path(p).read_text()


def oc(kubeconfig, *args):
    r = subprocess.run(["oc", "--request-timeout=40s", *args],
                       env={"KUBECONFIG": kubeconfig, "PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin"},
                       capture_output=True, text=True)
    if r.returncode:
        raise RuntimeError(r.stderr.strip()[:200])
    return r.stdout


# ---- text helpers: edit YAML as text so comments survive ----

def replace_name(text, old, new):
    return text.replace(old, new)


def block(text, key, indent=2):
    """The lines of a mapping entry `<indent>key:` and everything under it."""
    lines = text.split("\n")
    pat = " " * indent + key + ":"
    start = next((i for i, l in enumerate(lines) if l == pat), None)
    if start is None:
        return None
    end = start + 1
    while end < len(lines):
        l = lines[end]
        if l.strip() and not l.startswith(" " * (indent + 1)) and not l.lstrip().startswith("#"):
            break
        end += 1
    # leave trailing comment lines for the next entry
    while end > start + 1 and (not lines[end - 1].strip() or lines[end - 1].lstrip().startswith("#")) \
            and lines[end - 1].startswith(" " * indent) is False:
        end -= 1
    return start, end


def insert_after(text, anchor_line, new_lines):
    lines = text.split("\n")
    i = lines.index(anchor_line)
    return "\n".join(lines[:i + 1] + new_lines + lines[i + 1:])


class Plan:
    def __init__(self, root):
        self.root = Path(root)
        self.writes = {}  # path -> new text
        self.notes = []

    def get(self, rel):
        return self.writes.get(rel) or read(self.root / rel)

    def put(self, rel, text):
        self.writes[rel] = text

    def new(self, rel, text):
        if (self.root / rel).exists():
            die(f"{rel} already exists; refusing to overwrite it")
        self.writes[rel] = text


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--apps", required=True, help="oac-apps checkout to write into")
    ap.add_argument("--hub", required=True)
    ap.add_argument("--hypervisor", required=True)
    ap.add_argument("--name", required=True)
    ap.add_argument("--api-ip", required=True, help="from the hub's MetalLB range")
    ap.add_argument("--ingress-ip", required=True, help="from the hypervisor's MetalLB range")
    ap.add_argument("--sibling", help="a hosted cluster on the hub to copy naming from (default: the hypervisor)")
    ap.add_argument("--cpu", type=int, default=16)
    ap.add_argument("--memory", default="32Gi")
    ap.add_argument("--disk", default="120Gi")
    ap.add_argument("--cluster-network", default="10.140.0.0/14")
    ap.add_argument("--service-network", default="172.33.0.0/16")
    ap.add_argument("--machine-network", help="the hypervisor's pod network (read live if --hyp-kubeconfig)")
    ap.add_argument("--hub-kubeconfig")
    ap.add_argument("--hyp-kubeconfig")
    ap.add_argument("--apply", action="store_true", help="write the files (default: show the plan)")
    a = ap.parse_args()

    sib = a.sibling or a.hypervisor
    name, hub, hyp = a.name, a.hub, a.hypervisor
    if not re.fullmatch(r"[a-z][a-z0-9-]{1,30}", name):
        die("--name must be a lowercase DNS label")
    for ip in (a.api_ip, a.ingress_ip):
        ipaddress.ip_address(ip)
    root = Path(a.apps)
    for need in (f"hosted-clusters/{hub}", f"values/{hub}/{hyp}", f"values/{hub}/{sib}"):
        if not (root / need).is_dir():
            die(f"{root / need} is not a directory")

    p = Plan(root)
    problems = []

    # ---- preflight, read-only ----
    machine_net = a.machine_network
    if a.hyp_kubeconfig:
        try:
            net = json.loads(oc(a.hyp_kubeconfig, "get", "network.config", "cluster", "-o", "json"))
            machine_net = machine_net or net["spec"]["clusterNetwork"][0]["cidr"]
            nodes = json.loads(oc(a.hyp_kubeconfig, "get", "nodes", "-o", "json"))["items"]
            print(f"hypervisor {hyp}: {len(nodes)} nodes, pod network {machine_net}")
            svcs = json.loads(oc(a.hyp_kubeconfig, "get", "svc", "-A", "-o", "json"))["items"]
            for s in svcs:
                for i in s.get("status", {}).get("loadBalancer", {}).get("ingress", []) or []:
                    if i.get("ip") == a.ingress_ip:
                        problems.append(f"ingress IP {a.ingress_ip} is in use by {s['metadata']['namespace']}/{s['metadata']['name']}")
            if (root / f"hosted-clusters/{hub}/{name}").exists():
                problems.append(f"hosted-clusters/{hub}/{name} already exists")
            vm = oc(a.hyp_kubeconfig, "get", "hyperconverged", "-A", "--no-headers")
            if not vm.strip():
                problems.append(f"{hyp} has no HyperConverged: OpenShift Virtualization is not installed")
        except Exception as e:  # noqa: BLE001
            problems.append(f"could not read the hypervisor: {e}")
    if a.hub_kubeconfig:
        try:
            pools = json.loads(oc(a.hub_kubeconfig, "-n", "metallb-system", "get", "ipaddresspool", "-o", "json"))["items"]
            for pool in pools:
                for addr in pool["spec"]["addresses"]:
                    net = ipaddress.ip_network(addr, strict=False) if "-" not in addr else None
                    if net and ipaddress.ip_address(a.api_ip) in net:
                        problems.append(f"API IP {a.api_ip} is already in hub pool {pool['metadata']['name']} ({addr})")
            sec = oc(a.hub_kubeconfig, "-n", "clusters", "get", "secret", f"{hyp}-kubeconfig", "--no-headers", "--ignore-not-found")
            p.notes.append(f"hub secret {hyp}-kubeconfig: {'present' if sec.strip() else 'ABSENT (hcp-config adds the ExternalSecret; the Secrets Manager key must exist)'}")
        except Exception as e:  # noqa: BLE001
            problems.append(f"could not read the hub: {e}")
    if not machine_net:
        die("give --machine-network (the hypervisor's pod network) or --hyp-kubeconfig")

    # ---- the sibling's naming ----
    sib_values = read(root / f"hosted-clusters/{hub}/{sib}/values.yaml")
    rel = re.search(r"^release:\n(?:  .*\n)+", sib_values, re.M)
    if not rel:
        die(f"no release block in the sibling's values ({sib})")
    release = rel.group(0)

    # ---- 1. the cluster ----
    p.new(f"hosted-clusters/{hub}/{name}/values.yaml", f"""# A VM-backed test cluster on {hyp}: worker VMs there, control plane on
# {hub}. Written by tools/new-vm-cluster.py from {sib}'s naming.
clusterName: {name}
{release}
platform:
  type: KubeVirt
  kubevirt:
    # From the hub's hcp-config (hypervisorClusters).
    infraKubeConfigSecretName: {hyp}-kubeconfig

# Log in through MOC SSO. The Keycloak client comes from moc-keycloak, which
# writes its secret to cluster/{hub}/hostedcluster/{name}/keycloak-oidc.
# HyperShift removes kubeadmin once an identity provider is set.
oauth:
  mocsso:
    enabled: true

services:
  APIServer:
    # Pinned internal LoadBalancer IP from the hub's MetalLB pool. Without
    # it the worker VM's API hostname falls through to the hub router's
    # wildcard, which does not serve :6443, and no node ever joins.
    ipAddress: {a.api_ip}

ingress:
  # From the hypervisor's MetalLB pool {name}-ingress
  # (values/{hub}/{hyp}/metallb.yaml).
  ipAddress: {a.ingress_ip}

dns:
  enabled: true
  autoGenerate: true

networking:
  clusterNetwork:
    - cidr: {a.cluster_network}
  # The hypervisor's pod network; the chart has no default.
  machineNetwork:
    - cidr: {machine_net}
  serviceNetwork:
    - cidr: {a.service_network}

nodePools:
  - name: cpu
    replicas: 1
    cpu: {a.cpu}
    memory: {a.memory}
{CPU_POOL_COMMENT}    evictionStrategy: None
    # autoRepair stays off, the chart default.
    nodeDrainTimeout: 10m
    disk:
      size: {a.disk}
      storageClass: pure-fb-nfsv4
""")

    # ---- 2. the cluster's component values ----
    for f in ("cert-manager", "cluster-certificates", "rhacs"):
        src = read(root / f"values/{hub}/{sib}/{f}.yaml")
        p.new(f"values/{hub}/{name}/{f}.yaml", src.replace(sib, name))
    es = read(root / f"values/{hub}/{sib}/external-secrets.yaml")
    arn = re.search(r'roleArn: "(arn:aws:iam::\d+:role/)eso-[^"]*"', es)
    if not arn:
        die(f"no eso role ARN in {sib}'s external-secrets.yaml")
    p.new(f"values/{hub}/{name}/external-secrets.yaml", f"""clustersecretstores:
  aws:
    enabled: true
    region: us-east-1
    roleArn: "{arn.group(1)}eso-{name}"
    conditions:
      - namespaces:
          - openshift-config
""")
    p.new(f"values/{hub}/{name}/platform-hardening.yaml", f"""systemUseNotice:
  enabled: true
  banner: "TEST SYSTEM ({name}): authorized use only. Approved notice text pending."
  motd: |
    TEST SYSTEM ({name})
    This is a test cluster on {hub}. Use is limited to authorized
    users. The approved system use notice is pending.
imageConfig:
  enabled: false
  samplesRegistry: registry.redhat.io
olm:
  disableCopiedCSVs: true
""")
    p.new(f"values/{hub}/{name}/compliance-operator.yaml", """# The VM's disk is on the FlashBlade by way of the hypervisor's
# kubevirt-csi class, as on andalusia.
scanSetting:
  rawResultStorage:
    storageClassName: kubevirt-csi-infra-default
""")
    p.new(f"values/{hub}/{name}/namespace-guardrails-app.yaml", f"""_quota: &smallQuota
  pods: '10'
  services: '5'
  persistentvolumeclaims: '2'
  requests.storage: 20Gi
  services.nodeports: '0'
  services.loadbalancers: '0'

guardrails:
  # No MetalLB on this cluster, so the shared entry has nothing to guard.
  metallb-system: null
  # Made by HyperShift for the NodePool's in-place upgrade; empty between
  # rolls.
  {name}-worker-upgrade:
    ingress: {{}}
    quota: *smallQuota
  {name}:
    ingress: {{}}
    egress: {{}}
    quota: *smallQuota
  open-cluster-management-{name}:
    ingress: {{}}
    egress: {{}}
    quota: *smallQuota
""")

    # ---- 3. the hypervisor ----
    hc_rel = f"values/{hub}/{hyp}/hypervisor-cluster.yaml"
    hc = p.get(hc_rel)
    if re.search(rf"^\s*-\s*{re.escape(name)}\s*$", hc, re.M):
        die(f"{name} is already in {hc_rel}")
    if re.search(r"^hostedClusters:\s*\[\]\s*$", hc, re.M):
        hc = re.sub(r"^hostedClusters:\s*\[\]\s*$", f"hostedClusters:\n  - {name}", hc, flags=re.M)
    else:
        items = list(re.finditer(r"^  - .*$", hc, re.M))
        if not items:
            die(f"cannot find the hostedClusters list in {hc_rel}")
        last = items[-1].group(0)
        hc = insert_after(hc, last, [f"  - {name}"])
    p.put(hc_rel, hc)

    mb_rel = f"values/{hub}/{hyp}/metallb.yaml"
    mb = p.get(mb_rel)
    ing = ipaddress.ip_address(a.ingress_ip)
    for m in re.finditer(r"^      - (\d+\.\d+\.\d+\.\d+)-(\d+\.\d+\.\d+\.\d+)$", mb, re.M):
        lo, hi = ipaddress.ip_address(m.group(1)), ipaddress.ip_address(m.group(2))
        if lo <= ing <= hi:
            if ing == lo:
                mb = mb.replace(m.group(0), f"      - {ipaddress.ip_address(int(lo) + 1)}-{hi}")
                p.notes.append(f"shared MetalLB pool now starts at {ipaddress.ip_address(int(lo) + 1)}, so {ing} is the new pool's alone")
            elif ing == hi:
                mb = mb.replace(m.group(0), f"      - {lo}-{ipaddress.ip_address(int(hi) - 1)}")
            else:
                problems.append(f"ingress IP {ing} is inside the shared pool {lo}-{hi}; pick one at the edge or outside it")
    mb = mb.rstrip("\n") + f"""
  # {name}'s ingress, for its namespace only, and kept out of the shared
  # pool above.
  - name: {name}-ingress
    addresses:
      - {a.ingress_ip}/32
    serviceAllocation:
      namespaces:
        - clusters-{name}
"""
    p.put(mb_rel, mb)

    # ---- 4. the hub ----
    hcp_rel = f"values/{hub}/local-cluster/hcp-config.yaml"
    hcp = p.get(hcp_rel)
    if f"name: {hyp}" not in hcp:
        entry = f"  - name: {hyp}\n    awsSecretKey: cluster/{hub}/hostedcluster/{hyp}/kubeadmin\n"
        if re.search(r"^hypervisorClusters:", hcp, re.M):
            hcp = hcp.rstrip("\n") + "\n" + entry
        else:
            hcp = hcp.rstrip("\n") + ("\n# Hosted clusters whose workers are KubeVirt VMs on a hypervisor cluster: the\n"
                                      "# hub keeps a kubeconfig for each (an ExternalSecret, <name>-kubeconfig).\n"
                                      "hypervisorClusters:\n") + entry
        p.put(hcp_rel, hcp)

    def add_after(rel, anchor, new):
        t = p.get(rel)
        if anchor not in t.split("\n"):
            problems.append(f"{rel}: no line {anchor!r} to add after (add {name} by hand)")
            return
        if new in t.split("\n"):
            return
        p.put(rel, insert_after(t, anchor, [new]))

    al = f"values/{hub}/local-cluster/audit-logging.yaml"
    add_after(al, f"    - clusters-{sib}", f"    - clusters-{name}")
    add_after(al, f"    - {sib}", f"    - {name}")
    add_after(f"values/{hub}/local-cluster/etcd-backup.yaml", f"  - name: {sib}", f"  - name: {name}")

    gr = f"values/{hub}/local-cluster/namespace-guardrails-app.yaml"
    g = p.get(gr)
    for key in (f"klusterlet-{sib}", sib):
        b = block(g, key)
        if not b:
            problems.append(f"{gr}: no {key} entry to copy")
            continue
        lines = g.split("\n")
        seg = lines[b[0]:b[1]]
        new = [l.replace(sib, name) for l in seg]
        if f"  {key.replace(sib, name)}:" in lines:
            continue
        g = "\n".join(lines[:b[1]] + new + lines[b[1]:])
    p.put(gr, g)

    # ---- report ----
    print(f"\n{len(p.writes)} files for {name} on {hyp} (hub {hub}):")
    for rel in sorted(p.writes):
        print(f"  {'new  ' if not (root / rel).exists() else 'edit '} {rel}")
    for n in p.notes:
        print(f"note: {n}")
    for pr in problems:
        print(f"PROBLEM: {pr}")
    print(f"""
By hand, outside oac-apps:
  - moc-aws: roles eso-{name} and cert-manager-{name}
  - moc-keycloak: a client for {name}; its secret goes to cluster/{hub}/hostedcluster/{name}/keycloak-oidc
  - Secrets Manager: cluster/{hub}/hostedcluster/{hyp}/kubeadmin must hold the hypervisor's kubeconfig
  - the network team: {a.api_ip} (hub pool) and {a.ingress_ip} ({hyp} pool)
After the cluster is up: setup-oidc.sh -f -n, setup-acs.sh, a rescan, verify.sh.""")
    if problems:
        sys.exit(1)
    if not a.apply:
        print("\nPlan only. Run again with --apply to write the files.")
        return
    for rel, text in p.writes.items():
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text.rstrip("\n") + "\n")
    print("\nwritten.")
    if subprocess.run(["which", "helm"], capture_output=True).returncode:
        print("helm not found: render the hosted-cluster, metallb and hcp-config charts yourself")
        return
    checks = [
        ("hosted-cluster", [f"hosted-clusters/{hub}/values.yaml", f"hosted-clusters/{hub}/{name}/values.yaml"], f"kind: HostedCluster"),
        ("metallb", [f"values/{hub}/{hyp}/metallb.yaml"], f"name: {name}-ingress"),
        ("hcp-config", [f"values/{hub}/local-cluster/hcp-config.yaml"], f"name: {hyp}-kubeconfig"),
    ]
    bad = 0
    for chart, files, want in checks:
        subprocess.run(["helm", "dependency", "build", f"charts/{chart}"], cwd=root, capture_output=True)
        cmd = ["helm", "template", "t", f"charts/{chart}"] + [x for f in files for x in ("-f", f)]
        r = subprocess.run(cmd, cwd=root, capture_output=True, text=True)
        ok = r.returncode == 0 and want in r.stdout
        bad += not ok
        print(f"  render {chart}: {'ok' if ok else 'FAILED ' + r.stderr.strip()[:160]}")
    print("Next: tools/oac-apps-precheck.sh, then a draft PR.")
    if bad:
        sys.exit(1)


if __name__ == "__main__":
    main()
