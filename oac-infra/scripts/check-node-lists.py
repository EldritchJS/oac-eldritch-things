#!/usr/bin/env python3
"""Check that a hub's node lists name the same nodes.

Runbook 13.1: three hand-kept lists have to agree, and two of them fail
silently when a node is missing:

  oac-infra  hub-images/group_vars/<hub>/vars.yml   (masters, workers)
  oac-apps   values/<hub>/local-cluster/portworx.yaml   nodes:
  oac-infra  infra/inventory/00hosts.yaml           (node_name per BMC host)

Read-only. Exit 1 if anything disagrees.

  check-node-lists.py <hub> --infra <oac-infra checkout> --apps <oac-apps checkout>
"""
import argparse
import re
import sys
from pathlib import Path

import yaml

failures = 0


def ok(msg):
    print("PASS  " + msg)


def bad(msg):
    global failures
    failures += 1
    print("FAIL  " + msg)


def info(msg):
    print("INFO  " + msg)


def hosts_of(group, cluster, found=None):
    """Hosts under the first group whose vars name this cluster."""
    if found is None:
        found = []
    if (group.get("vars") or {}).get("cluster") == cluster:
        collect(group, found)
        return found
    for child in (group.get("children") or {}).values():
        hosts_of(child or {}, cluster, found)
        if found:
            return found
    return found


def collect(group, out):
    for name, h in (group.get("hosts") or {}).items():
        out.append((name, (h or {}).get("node_name")))
    for child in (group.get("children") or {}).values():
        collect(child or {}, out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("hub")
    ap.add_argument("--infra", required=True, type=Path)
    ap.add_argument("--apps", required=True, type=Path)
    a = ap.parse_args()

    vars_path = a.infra / "hub-images/group_vars" / a.hub / "vars.yml"
    v = yaml.safe_load(vars_path.read_text())

    masters = {}
    for k, val in v.items():
        m = re.fullmatch(r"master(\d+)_hostname", k)
        if m:
            masters[val] = int(m.group(1))
    workers = {w["hostname"]: w for w in (v.get("workers") or [])}
    nodes = set(masters) | set(workers)
    info("%s: %d masters, %d workers in vars.yml" % (a.hub, len(masters), len(workers)))

    # Fields the install and the LVMS MachineConfig read.
    # A hub whose masters have no etcd disk (se-core) sets no etcd WWNs at all;
    # one that sets it on some masters must set it on all.
    etcd_disk = any(v.get("master%d_etcd_drive_wwn" % i) for i in masters.values())
    for n, i in masters.items():
        for f in ("ip", "mac", "install_drive_serial") + (("etcd_drive_wwn",) if etcd_disk else ()):
            if not v.get("master%d_%s" % (i, f)):
                bad("vars.yml: master%d (%s) has no %s" % (i, n, f))
    for n, w in workers.items():
        for f in ("ip", "mac", "install_drive_serial", "lvms_drive_wwn"):
            if not w.get(f):
                bad("vars.yml: worker %s has no %s (a missing lvms_drive_wwn leaves the node without /dev/mapper/lvms)" % (n, f))
    # An unquoted 0x... parses as an integer and renders back in decimal.
    wwns = [("master%d_etcd_drive_wwn" % i, v.get("master%d_etcd_drive_wwn" % i)) for i in masters.values()]
    wwns += [("worker %s lvms_drive_wwn" % n, w.get("lvms_drive_wwn")) for n, w in workers.items()]
    for label, val in wwns:
        if val is not None and not isinstance(val, str):
            bad("vars.yml: %s is %s, not a quoted string; it would render in decimal" % (label, type(val).__name__))
    if failures == 0:
        ok("vars.yml: every node has its fields, and the WWNs are quoted")

    # Portworx: workers only (the masters run no workloads and mount nothing).
    px_path = a.apps / "values" / a.hub / "local-cluster/portworx.yaml"
    if not px_path.exists():
        px_path = a.apps / "values" / a.hub / "portworx.yaml"
    if workers:
        if px_path.exists():
            px = yaml.safe_load(px_path.read_text()) or {}
            px_nodes = {n["name"] for n in (px.get("nodes") or [])}
            for n in sorted(set(workers) - px_nodes):
                bad("portworx.yaml: worker %s is not in nodes:, so its br-storage has no port and the CSI pods reach nothing" % n)
            for n in sorted(px_nodes - set(workers)):
                bad("portworx.yaml: nodes: lists %s, which vars.yml does not have as a worker" % n)
            if px_nodes == set(workers):
                ok("portworx.yaml nodes: match the %d workers" % len(workers))
        else:
            bad("no portworx.yaml for %s under %s" % (a.hub, a.apps / "values"))
    else:
        info("no workers in vars.yml: portworx nodes: not compared")

    # 00hosts.yaml: each host's node_name, lower-cased, is the node's hostname.
    inv = yaml.safe_load((a.infra / "infra/inventory/00hosts.yaml").read_text())
    hosts = hosts_of(inv["all"], a.hub)
    if not hosts:
        info("00hosts.yaml has no group for cluster %s: BMC hosts not compared" % a.hub)
    else:
        names = {(nn or "").lower() for _, nn in hosts}
        for n in sorted(nodes - names):
            bad("00hosts.yaml: no BMC host with node_name %s" % n.upper())
        for n in sorted(names - nodes):
            bad("00hosts.yaml: host node_name %s is not a node in vars.yml" % n.upper())
        if names == nodes:
            ok("00hosts.yaml has a BMC host for each of the %d nodes" % len(nodes))

    print("%d check(s) failed" % failures if failures else "All checks passed.")
    sys.exit(1 if failures else 0)


main()
