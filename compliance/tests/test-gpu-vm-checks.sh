#!/usr/bin/env bash
# Unit test for lib/gpu-vm-checks.py. No cluster required.
#
# The checks guard situations a healthy cluster should never be in: GPU VMs
# from two tenants on one node, a GPU VM that blocks drains, a passthrough
# resource the webhook would reject, a GPU VM on a containerDisk, a VM label
# the GPU Operator ignores. A live cluster that is set up properly
# can only show the PASS side, so each FAIL path is exercised here with
# synthetic objects. Calls the same file cluster-acceptance.sh uses.
set -uo pipefail
cd "$(dirname "$0")/.."

if [ -t 1 ]; then G=$'\e[32m'; R=$'\e[31m'; N=$'\e[0m'; else G=""; R=""; N=""; fi
pass=0; fail=0
ok()  { printf '  %sPASS%s %s\n' "$G" "$N" "$*"; pass=$((pass+1)); }
bad() { printf '  %sFAIL%s %s\n' "$R" "$N" "$*"; fail=$((fail+1)); }

CHECKS=lib/gpu-vm-checks.py
[ -f "$CHECKS" ] || { echo "missing $CHECKS" >&2; exit 2; }
grep -q "gpu-vm-checks.py" tests/cluster-acceptance.sh \
  || { echo "cluster-acceptance.sh no longer calls $CHECKS -- test is testing nothing" >&2; exit 2; }

D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
RES=nvidia.com/GH100_H100_SXM5_80GB

# Fixture builders. Each writes one oc-style {"items": [...]} file.
nodes() { # nodes <name:mode:resource=qty>...
  python3 - "$@" > "$D/nodes.json" <<'EOF'
import json, sys
items = []
for a in sys.argv[1:]:
    name, mode, alloc = a.split(":", 2)
    r, q = alloc.split("=")
    items.append({"metadata": {"name": name, "labels": {"nvidia.com/gpu.workload.config": mode}},
                  "status": {"allocatable": {r: q}}})
print(json.dumps({"items": items}))
EOF
}
vms() { # vms <kind:ns/name:node-or-strategy:gpu|nogpu|gpu-cd>...
  python3 - "$@" > "$D/vms.json" <<'EOF'
import json, sys
items = []
for a in sys.argv[1:]:
    kind, nsname, extra, gpu = a.split(":")
    ns, name = nsname.split("/")
    devices = {"gpus": [{"name": "g", "deviceName": "nvidia.com/GH100_H100_SXM5_80GB"}]} \
        if gpu.startswith("gpu") else {}
    spec = {"domain": {"devices": devices}}
    if gpu == "gpu-cd":
        spec["volumes"] = [{"name": "rootdisk", "containerDisk": {"image": "quay.io/x/y"}}]
    if kind == "VirtualMachineInstance":
        items.append({"kind": kind, "metadata": {"namespace": ns, "name": name},
                      "spec": spec, "status": {"phase": "Running", "nodeName": extra}})
    else:
        if extra != "-":
            spec["evictionStrategy"] = extra
        items.append({"kind": kind, "metadata": {"namespace": ns, "name": name},
                      "spec": {"template": {"spec": spec}}})
print(json.dumps({"items": items}))
EOF
}
crs() { # crs <hco-eviction|-> <hco-permitted> <kv-permitted>   permitted: res=ext,... or -
  # HCO_LAYOUT=v1beta1 puts the HCO settings at spec, as before CNV 4.22.
  python3 - "$@" "$D" "${HCO_LAYOUT:-v1}" <<'EOF'
import json, sys
ev, hp, kp, d, layout = sys.argv[1:]
def phd(s):
    if s == "-":
        return {}
    devs = []
    for e in s.split(","):
        r, ext = e.split("=")
        devs.append({"pciDeviceSelector": "10DE:2330", "resourceName": r,
                     "externalResourceProvider": ext == "true"})
    return {"pciHostDevices": devs}
hco = {"permittedHostDevices": phd(hp)}
if ev != "-":
    hco["evictionStrategy"] = ev
spec = hco if layout == "v1beta1" else {"virtualization": hco}
json.dump({"items": [{"spec": spec}]}, open(f"{d}/hco.json", "w"))
json.dump({"items": [{"spec": {"configuration": {"permittedHostDevices": phd(kp)}}}]},
          open(f"{d}/kv.json", "w"))
EOF
}
cpol() { # cpol <enabled|disabled|none> [defaultWorkload] [mode]
  python3 - "$@" > "$D/cp.json" <<'EOF'
import json, sys
state = sys.argv[1]
if state == "none":
    print(json.dumps({"items": []})); sys.exit()
sw = {"enabled": state == "enabled"}
if len(sys.argv) > 2:
    sw["defaultWorkload"] = sys.argv[2]
if len(sys.argv) > 3:
    sw["mode"] = sys.argv[3]
print(json.dumps({"items": [{"spec": {"sandboxWorkloads": sw}}]}))
EOF
}
nss() { # nss <namespace=node-selector>...   (an empty selector: no annotation)
  python3 - "$@" > "$D/ns.json" <<'EOF2'
import json, sys
items = []
for a in sys.argv[1:]:
    name, sel = a.split("=", 1)
    ann = {"openshift.io/node-selector": sel} if sel else {}
    items.append({"metadata": {"name": name, "annotations": ann}})
print(json.dumps({"items": items}))
EOF2
}
run() { python3 "$CHECKS" "$D/nodes.json" "$D/vms.json" "$D/hco.json" "$D/kv.json" "$D/cp.json" "$D/ns.json"; }

expect() { # expect <label> <LEVEL> <check> <substring>
  local out; out=$(run)
  if printf '%s\n' "$out" | awk -F'\t' -v l="$2" -v c="$3" -v s="$4" \
       '$1==l && $2==c && index($3,s) {f=1} END {exit !f}'; then
    ok "$1"
  else
    bad "$1"; printf '%s\n' "$out" | sed 's/^/        /'
  fi
}
expect_none() { # expect_none <label> <LEVEL>
  local out; out=$(run)
  if printf '%s\n' "$out" | awk -F'\t' -v l="$2" '$1==l {f=1} END {exit f}'; then
    ok "$1"
  else
    bad "$1"; printf '%s\n' "$out" | sed 's/^/        /'
  fi
}

echo "gpu-vm-checks.py"

# A properly set up cluster: one tenant per node, VMs set to None, the
# resource permitted on both CRs.
nodes "n1:vm-passthrough:$RES=4" "n2:container:nvidia.com/gpu=4"
vms "VirtualMachine:alice/vm1:None:gpu" "VirtualMachineInstance:alice/vm1:n1:gpu" \
    "VirtualMachineInstance:bob/plain:n1:nogpu"
crs LiveMigrate "$RES=true" "$RES=true"
cpol enabled container
nss "alice=kubernetes.io/hostname=n1" "bob="
expect_none "healthy cluster: nothing fails" FAIL
expect_none "healthy cluster: nothing warns" WARN

# tenancy
vms "VirtualMachineInstance:alice/vm1:n1:gpu" "VirtualMachineInstance:bob/vm2:n1:gpu"
expect "two tenants' GPU VMs on one node fail" FAIL tenancy "n1 runs GPU VMs from 2 namespaces: alice, bob"
vms "VirtualMachineInstance:alice/vm1:n1:gpu" "VirtualMachineInstance:bob/vm2:n2:gpu"
expect "two tenants on separate nodes pass" PASS tenancy "n2 runs GPU VMs from one namespace (bob)"
vms "VirtualMachineInstance:alice/vm1:n1:gpu" "VirtualMachineInstance:bob/plain:n1:nogpu"
expect_none "a non-GPU VM from another tenant does not count" FAIL

# eviction
crs - "$RES=true" "$RES=true"
vms "VirtualMachine:alice/vm1:-:gpu"
expect "GPU VM inheriting the unset HCO default fails" FAIL eviction "LiveMigrate (from the HyperConverged)"
vms "VirtualMachine:alice/vm1:LiveMigrate:gpu"
expect "GPU VM with its own LiveMigrate fails" FAIL eviction "LiveMigrate (own)"
crs None "$RES=true" "$RES=true"
vms "VirtualMachine:alice/vm1:-:gpu"
expect "GPU VM inheriting HCO None passes" PASS eviction "None (from the HyperConverged)"
crs LiveMigrate "$RES=true" "$RES=true"
vms "VirtualMachine:alice/vm1:LiveMigrateIfPossible:gpu" "VirtualMachine:bob/plain:-:nogpu"
expect_none "LiveMigrateIfPossible passes; a non-GPU VM is not checked" FAIL

# permitted
vms
crs LiveMigrate "$RES=true" -
expect "resource missing from KubeVirt fails" FAIL permitted "of KubeVirt"
crs LiveMigrate - -
expect "resource missing from both fails" FAIL permitted "of HyperConverged and KubeVirt"
crs LiveMigrate "$RES=false" "$RES=true"
expect "externalResourceProvider false fails" FAIL permitted "externalResourceProvider false on HyperConverged"
HCO_LAYOUT=v1beta1 crs None "$RES=true" "$RES=true"
vms "VirtualMachine:alice/vm1:-:gpu"
expect "v1beta1 layout: HCO None at spec is read" PASS eviction "None (from the HyperConverged)"
expect_none "v1beta1 layout: permitted at spec is read" FAIL
nodes "n1:vm-passthrough:$RES=0" "n2:container:nvidia.com/gpu=4"
crs LiveMigrate - -
expect "nothing advertised: nothing to permit" PASS permitted "no node advertises a passthrough GPU"

# disk
nodes "n1:vm-passthrough:$RES=4"
crs None "$RES=true" "$RES=true"
vms "VirtualMachine:alice/vm1:None:gpu-cd"
expect "GPU VM on a containerDisk warns" WARN disk "boots from containerDisk rootdisk"
vms "VirtualMachine:alice/vm1:None:gpu" "VirtualMachine:bob/plain:-:nogpu"
expect "GPU VM on a DataVolume passes" PASS disk "uses no containerDisk"

# sandbox
cpol disabled
expect "VM label with sandboxWorkloads off fails" FAIL sandbox "does nothing"
cpol none
expect "VM label with no ClusterPolicy fails" FAIL sandbox "no ClusterPolicy"
cpol enabled vm-passthrough
expect "defaultWorkload other than container warns" WARN sandbox "every unlabelled GPU node serves VMs"
cpol enabled
expect "unset defaultWorkload counts as container" PASS sandbox "defaultWorkload container"
cpol enabled container kata
expect "sandbox mode kata warns" WARN sandbox "GPUs go to Kata"
nodes "n2:container:nvidia.com/gpu=4"
cpol disabled
expect "sandbox off with no VM label passes" PASS sandbox "no node labelled for VMs"

# The ClusterPolicy's default mode counts for an unlabelled node
# (compliant-dev-workload0 labels none).
python3 - "$D" "$RES" <<'EOF2'
import json, sys
d, res = sys.argv[1:]
json.dump({"items": [{"metadata": {"name": "n3", "labels": {}}, "status": {"allocatable": {res: "2"}}}]},
          open(f"{d}/nodes.json", "w"))
EOF2
vms
crs None - -
cpol enabled vm-passthrough
expect "unlabelled node in the default vm-passthrough mode is checked" FAIL permitted "(on n3) not in permittedHostDevices"
cpol enabled container
expect "unlabelled node in the default container mode is not" PASS permitted "no node advertises a passthrough GPU"

# pinning
cpol enabled container
vms "VirtualMachineInstance:alice/vm1:n1:gpu" "VirtualMachineInstance:bob/vm2:n2:gpu"
nss "alice=kubernetes.io/hostname=n1" "bob=kubernetes.io/hostname=n2"
expect "each GPU tenant pinned to its own node passes" PASS pinning "bob pinned to n2"
nss "alice=kubernetes.io/hostname=n1" "bob=kubernetes.io/hostname=n1"
expect "two GPU tenants pinned to one node fail" FAIL pinning "n1 has GPU VMs from several pinned namespaces: alice, bob"
nss "alice=kubernetes.io/hostname=n1" "bob="
expect "an unpinned GPU tenant warns" WARN pinning "bob runs GPU VMs but has no openshift.io/node-selector"
nss "alice=kubernetes.io/hostname=n1" "bob=node-role.kubernetes.io/worker="
expect "a selector without a hostname warns" WARN pinning "without kubernetes.io/hostname"
nss "alice=kubernetes.io/hostname=n1" "bob=kubernetes.io/hostname=n9"
expect "pinned elsewhere than its VM runs warns" WARN pinning "bob is pinned to n9 but its GPU VM runs on n2"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
