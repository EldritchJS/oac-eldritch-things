#!/usr/bin/env bash
# Verification harness — compliance + GPU + virtualisation. Written for
# jetty; runs on any standalone cluster or hub (compliant-dev-infra,
# MOC-issues #777). GPU tests skip on clusters without GPUs.
#
# READ-ONLY. Every check here inspects state; none mutates the cluster.
# The mutating test (GPU switch turnaround, T-08) is a separate script:
#   ./gpu-switch-timing.sh
#
# Purpose: a regression net to run BEFORE and AFTER cluster hardening.
# Remediating the 800-171 baseline is ~377 MachineConfigs and a rolling reboot
# of every node; this proves FIPS, compliance posture, ACS, and BOTH GPU
# modalities still work on the other side.
#
# Usage:
#   ./verify.sh                  # run everything
#   ./verify.sh -t t01,t06,t07   # run a subset
#   ./verify.sh -l               # list tests
#   ./verify.sh --save-baseline  # record current FAIL counts as the baseline
#
# The baseline is per cluster: baseline-<cluster>.txt (jetty's is
# baseline-fail-counts.txt), <cluster> from the API server's hostname.
#
# Exit: 0 all passed, 1 one or more FAILed. WARN/SKIP do not fail the run.
set -uo pipefail

SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"   # before the cd: -l and --help read this file
cd "$(dirname "$0")" || exit 2

# Where this script finds its other files. The defaults are the layout it was
# written in (lib/ beside tests/, the accepted-exception lists and baselines in
# this directory), so nothing changes unless you set these.
#   VERIFY_LIB_DIR   the directory holding tls-probe.py and gpu-claims.py
#   VERIFY_DATA_DIR  the directory holding the *-accepted.txt lists and where
#                    baseline-<cluster>.txt is read and written
# The individual lists can still be overridden one by one (OPERATOR_FIPS_ACCEPTED
# and the others below).
VERIFY_HOME="$(pwd)"
VERIFY_LIB_DIR="${VERIFY_LIB_DIR:-$VERIFY_HOME/../lib}"
VERIFY_DATA_DIR="${VERIFY_DATA_DIR:-$VERIFY_HOME}"
DEVICE_RESOURCE="${DEVICE_RESOURCE:-}"   # passthrough resource; read from each node when empty
export DEVICE_RESOURCE
GPU_NS=nvidia-gpu-operator
CO_NS=openshift-compliance
ACS_NS=stackrox
SCAN_MAX_AGE_HOURS="${SCAN_MAX_AGE_HOURS:-48}"
BACKUP_MAX_AGE_HOURS="${BACKUP_MAX_AGE_HOURS:-26}"   # nightly + slack for one retried night

PASS=0; FAIL=0; WARN=0; SKIP=0; ONLY=""; SAVE_BASELINE=0

while [ $# -gt 0 ]; do
  case "$1" in
    -t) ONLY="$2"; shift 2 ;;
    -l) grep -oE '^run_t[0-9]+\(\)' "$SELF" | tr -d '()' | sed 's/run_//'; exit 0 ;;
    --save-baseline) SAVE_BASELINE=1; shift ;;
    -h|--help) sed -n '2,22p' "$SELF"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

if [ -t 1 ]; then G=$'\e[32m'; R=$'\e[31m'; Y=$'\e[33m'; B=$'\e[1m'; N=$'\e[0m'
else G=""; R=""; Y=""; B=""; N=""; fi

hdr()  { printf '\n%s== %s ==%s\n' "$B" "$*" "$N"; }
ok()   { printf '  %sPASS%s %s\n' "$G" "$N" "$*"; PASS=$((PASS+1)); }
bad()  { printf '  %sFAIL%s %s\n' "$R" "$N" "$*"; FAIL=$((FAIL+1)); }
warn() { printf '  %sWARN%s %s\n' "$Y" "$N" "$*"; WARN=$((WARN+1)); }
skip() { printf '  SKIP %s\n' "$*"; SKIP=$((SKIP+1)); }
info() { printf '       %s\n' "$*"; }

jp() { oc get "$1" "${2:-}" ${3:+-n "$3"} -o jsonpath="$4" 2>/dev/null; }

# Pods in a namespace on a given node, as text. Returned via a variable rather
# than piped, because `set -o pipefail` + `grep -q` is a trap: grep exits on
# the first match, oc gets SIGPIPE (141), and pipefail reports the whole
# pipeline as failed even though the match succeeded. That produced a false
# "no driver daemonset Running" here once already.
pods_on() { oc get pods -n "$1" --field-selector "spec.nodeName=$2" --no-headers 2>/dev/null; }
has_line() { printf '%s\n' "$1" | grep -qE "$2"; }

# --------------------------------------------------------------- T-01 ------
run_t01() {
  hdr "T-01  FIPS mode on every node"
  local nodes bad_nodes=0
  nodes=$(oc get nodes -o name 2>/dev/null | sed 's|node/||')
  [ -z "$nodes" ] && { bad "cannot list nodes"; return; }
  for n in $nodes; do
    local out fips cmdline policy attempt
    # `oc debug` schedules a pod and intermittently fails to start one. Retry
    # before reporting: a flaky FAIL in a regression suite is worse than a slow
    # one, because people stop believing it.
    out=""
    for attempt in 1 2 3; do
      out=$(oc debug "node/$n" -n default --quiet -- chroot /host /bin/bash -c \
        'printf "%s|%s|%s" "$(cat /proc/sys/crypto/fips_enabled 2>/dev/null)" \
          "$(grep -o "fips=1" /proc/cmdline || echo MISSING)" \
          "$(update-crypto-policies --show 2>/dev/null)"' 2>/dev/null | tr -d '\r')
      case "$out" in *"|"*) break ;; esac   # got a usable reading
      [ "$attempt" -lt 3 ] && sleep 5
    done
    case "$out" in
      *"|"*) ;;
      *) # A hosted spoke may not allow debug pods: that is "unknown", not "off".
         if [ "$(jp infrastructure cluster "" '{.status.controlPlaneTopology}')" = External ]; then
           warn "$n  could not read FIPS state (no debug pod on this hosted cluster); check the HostedCluster's spec.fips on the hub"
         else
           bad "$n  could not read FIPS state after 3 attempts (oc debug failed)"; bad_nodes=$((bad_nodes+1))
         fi
         continue ;;
    esac
    fips="${out%%|*}"; policy="${out##*|}"; cmdline=$(echo "$out" | cut -d'|' -f2)
    if [ "$fips" = "1" ] && [ "$cmdline" = "fips=1" ] && [ "$policy" = "FIPS" ]; then
      ok "$n  fips_enabled=1 cmdline=fips=1 policy=FIPS"
    else
      bad "$n  fips_enabled='$fips' cmdline='$cmdline' policy='$policy'"
      bad_nodes=$((bad_nodes+1))
    fi
  done
  [ "$bad_nodes" -gt 0 ] && info "FIPS cannot be enabled post-install. A failure here means drift or a rebuilt node."
}

# --------------------------------------------------------------- T-02 ------
run_t02() {
  hdr "T-02  FIPS validation (CMVP 140-3)"
  info "FIPS *mode* (T-01) is not FIPS *validation*. Record: ./fips-cmvp-certificates.md"
  local rec=./fips-cmvp-certificates.md reviewed certified img p n v
  if [ ! -f "$rec" ]; then
    warn "No CMVP certificate record ($rec). Document the 140-3 status of the"
    info "RHEL modules (OpenSSL FIPS provider, kernel crypto API, GnuTLS, libgcrypt)."
    return
  fi
  ok "CMVP certificate record present"
  reviewed=$(sed -n 's/^REVIEWED_RHCOS=//p' "$rec")
  certified=$(sed -n 's/^CERTIFIED_OPENSSL_PROVIDER_VERSION=//p' "$rec")

  # Every node must run the RHCOS the record was reviewed against; module
  # versions move with RHCOS, so a new one means the record is stale.
  img=$(oc get nodes -o jsonpath='{range .items[*]}{.status.nodeInfo.osImage}{"\n"}{end}' | sort -u)
  if [ "$img" = "$reviewed" ]; then
    ok "record reviewed against the running RHCOS ($img)"
  else
    warn "RHCOS changed since the record was reviewed — re-review it"
    info "reviewed: $reviewed"; info "running:  $(printf '%s' "$img" | tr '\n' ';')"
  fi

  # Running OpenSSL FIPS provider version, per node, read through the
  # machine-config-daemon pods (host / at /rootfs) so no debug pods are made.
  local mismatch="" seen=""
  for p in $(oc get pods -n openshift-machine-config-operator -l k8s-app=machine-config-daemon -o name 2>/dev/null); do
    n=$(oc get "$p" -n openshift-machine-config-operator -o jsonpath='{.spec.nodeName}')
    v=$(oc exec -n openshift-machine-config-operator "$p" -c machine-config-daemon -- \
        chroot /rootfs sh -c 'openssl list -providers 2>/dev/null' 2>/dev/null \
        | awk '/fips/{f=1} f&&/version:/{print $2; exit}')
    seen="$seen $n=${v:-unknown}"
    [ "$v" = "$certified" ] || mismatch="$mismatch $n(${v:-unknown})"
  done
  if [ -z "$seen" ]; then
    warn "could not read the OpenSSL FIPS provider version from any node"
  elif [ -z "$mismatch" ]; then
    ok "OpenSSL FIPS provider is the certified version ($certified) on all nodes"
  else
    warn "OpenSSL FIPS provider is NOT the certified version $certified on:$mismatch"
    info "See fips-cmvp-certificates.md §1 — validation of the running build in process."
  fi
}

# --------------------------------------------------------------- T-03 ------
run_t03() {
  hdr "T-03  Compliance scans fresh and not regressed"
  local suites
  suites=$(oc get compliancesuite -n "$CO_NS" -o name 2>/dev/null | sed 's|.*/||')
  [ -z "$suites" ] && { bad "no ComplianceSuites found"; return; }
  for s in $suites; do
    local phase; phase=$(jp compliancesuite "$s" "$CO_NS" '{.status.phase}')
    [ "$phase" = "DONE" ] && ok "suite $s phase=DONE" || bad "suite $s phase=$phase"
  done

  # Freshness: newest ComplianceScan endTimestamp.
  #
  # NOT the newest ComplianceCheckResult creationTimestamp — a rescan UPDATES
  # existing CCRs in place rather than recreating them, so their
  # creationTimestamp is frozen at whenever the rule first appeared. Measured
  # directly: CCRs read 20:09:35Z while the scan that had just finished read
  # 22:10:40Z. Using the CCR timestamp makes freshness drift upward forever and
  # eventually false-WARN "scans may have stopped" on a perfectly healthy
  # nightly schedule. endTimestamp is the only field that tracks actual runs.
  local newest age_h
  newest=$(oc get compliancescan -n "$CO_NS" -o jsonpath='{range .items[*]}{.status.endTimestamp}{"\n"}{end}' 2>/dev/null | grep . | sort | tail -1)
  if [ -n "$newest" ]; then
    age_h=$(python3 -c "
import datetime,sys
t=datetime.datetime.strptime('$newest','%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=datetime.timezone.utc)
print(int((datetime.datetime.now(datetime.timezone.utc)-t).total_seconds()//3600))")
    [ "$age_h" -le "$SCAN_MAX_AGE_HOURS" ] \
      && ok "results ${age_h}h old (<= ${SCAN_MAX_AGE_HOURS}h)" \
      || warn "results ${age_h}h old (> ${SCAN_MAX_AGE_HOURS}h) — scans may have stopped"

    # Absolute age is not enough. The documented workflow is "run this after
    # each remediation stage", and a scan can sit comfortably inside the 48h
    # window while still PREDATING the change you are trying to verify.
    #
    # That happened for real: stage 2 applied 377 MachineConfigs and rebooted
    # every node at 12:58-13:09Z, but the newest scan was the 01:02Z nightly.
    # T-03 reported "12h old" and "matches baseline" — a green result that
    # described the cluster as it was BEFORE the hardening. The baseline
    # comparison below is meaningless whenever this is true.
    local newest_mc
    newest_mc=$(oc get mc -o jsonpath='{range .items[*]}{.metadata.creationTimestamp}{"\n"}{end}' 2>/dev/null \
      | grep . | sort | tail -1)
    if [ -n "$newest_mc" ] && [ "$newest_mc" \> "$newest" ]; then
      warn "STALE: newest MachineConfig ($newest_mc) is NEWER than the newest"
      info "     scan ($newest). These results predate the last cluster change,"
      info "     so the baseline comparison below does NOT reflect current state."
      info "     Rescan before trusting it:"
      info "       for s in \$(oc get compliancescan -n $CO_NS -o name | sed 's|.*/||'); do"
      info "         oc annotate compliancescan \$s -n $CO_NS compliance.openshift.io/rescan= --overwrite; done"
    fi
  fi

  # regression vs baseline
  local cur; cur=$(mktemp)
  for scan in $(oc get compliancescan -n "$CO_NS" -o name 2>/dev/null | sed 's|.*/||'); do
    local n; n=$(oc get ccr -n "$CO_NS" \
      -l "compliance.openshift.io/scan-name=$scan,compliance.openshift.io/check-status=FAIL" \
      --no-headers 2>/dev/null | wc -l | tr -d ' ')
    echo "$scan $n" >> "$cur"
  done
  if [ "$SAVE_BASELINE" = "1" ]; then
    cp "$cur" "$BASELINE_FILE"; ok "baseline saved -> $BASELINE_FILE"; cat "$cur" | sed 's/^/       /'
  elif [ -f "$BASELINE_FILE" ]; then
    while read -r scan n; do
      local base; base=$(awk -v s="$scan" '$1==s{print $2}' "$BASELINE_FILE")
      if [ -z "$base" ]; then warn "$scan: $n FAIL (new scan, no baseline)"
      elif [ "$n" -gt "$base" ]; then bad "$scan: $n FAIL (baseline $base) — REGRESSED"
      elif [ "$n" -lt "$base" ]; then ok "$scan: $n FAIL (baseline $base) — improved"
      else ok "$scan: $n FAIL (matches baseline)"; fi
    done < "$cur"
  else
    warn "no baseline file; run --save-baseline to create one"
    cat "$cur" | sed 's/^/       /'
  fi
  rm -f "$cur"

  # Rules disabled in the jetty TailoredProfiles as SCANNER FALSE POSITIVES
  # are checked here directly, so disabling the rule does not stop testing
  # the control. ocp4-openshift-api-server-audit-log-path (OCPBUGS-126610):
  # the content reads the wrong ConfigMap; this reads the right one.
  local oas_path
  if is_hosted; then
    # HyperShift: the config is YAML in the hub's control plane namespace.
    if [ -z "${HUB_KUBECONFIG:-}" ]; then
      skip "hosted cluster: openshift-apiserver runs on the hub; set HUB_KUBECONFIG to check its audit-log-path"
      return
    fi
    oas_path=$(hub_oc get configmap openshift-apiserver -n "$HCP_NS" -o jsonpath='{.data.config\.yaml}' 2>/dev/null \
      | python3 -c 'import sys,yaml; print(((yaml.safe_load(sys.stdin) or {}).get("apiServerArguments",{}).get("audit-log-path") or [""])[0])' 2>/dev/null)
  else
    oas_path=$(oc get configmap config -n openshift-apiserver -o jsonpath='{.data.config\.yaml}' 2>/dev/null \
      | python3 -c 'import json,sys; print((json.load(sys.stdin).get("apiServerArguments",{}).get("audit-log-path") or [""])[0])' 2>/dev/null)
  fi
  [ "$oas_path" = "/var/log/openshift-apiserver/audit.log" ] \
    && ok "openshift-apiserver audit-log-path set ($oas_path) — checked here; scanner rule disabled (OCPBUGS-126610)" \
    || bad "openshift-apiserver audit-log-path is '${oas_path:-unset}', expected /var/log/openshift-apiserver/audit.log"
}

# --------------------------------------------------------------- T-04 ------
run_t04() {
  hdr "T-04  Raw ARF evidence is archived"
  local enabled pvcs
  for ss in $(oc get scansetting -n "$CO_NS" -o name 2>/dev/null | sed 's|.*/||'); do
    enabled=$(jp scansetting "$ss" "$CO_NS" '{.rawResultStorage.enabled}')
    if [ "$enabled" = "false" ]; then
      warn "ScanSetting $ss has rawResultStorage.enabled=false — results are NOT durable audit evidence"
    fi
  done
  pvcs=$(oc get pvc -n "$CO_NS" --no-headers 2>/dev/null | grep -c Bound)
  [ "${pvcs:-0}" -gt 0 ] \
    && ok "$pvcs bound result PVC(s) in $CO_NS" \
    || bad "no bound result PVCs — raw ARF is not being archived"
}

# --------------------------------------------------------------- T-05 ------
run_t05() {
  hdr "T-05  RHACS healthy"
  local c s
  if is_hosted; then
    # Central is the hub's; this cluster runs only the SecuredCluster.
    c=$(hub_oc get central stackrox-central-services -n "$ACS_NS" -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null)
    [ -z "${HUB_KUBECONFIG:-}" ] && c="unknown (hosted: set HUB_KUBECONFIG to check the hub's Central)"
  else
    c=$(jp central stackrox-central-services "$ACS_NS" '{.status.conditions[?(@.type=="Available")].status}')
  fi
  s=$(jp securedcluster stackrox-secured-cluster-services "$ACS_NS" '{.status.conditions[?(@.type=="Available")].status}')
  [ "$c" = "True" ] && ok "Central Available" || bad "Central Available=$c"
  [ "$s" = "True" ] && ok "SecuredCluster Available" || bad "SecuredCluster Available=$s"
  # Count pods whose READY column is not n/n, excluding Completed.
  # Deliberately awk, not `grep -E '([0-9]+)/\1'` — ERE backreferences are not
  # portable (they work in BSD/GNU grep, fail in ugrep), and a grep that errors
  # returns empty, which can read as "nothing wrong".
  local notready
  notready=$(oc get pods -n "$ACS_NS" --no-headers 2>/dev/null \
    | awk '{split($2,a,"/"); if ($3!="Completed" && (a[1]!=a[2] || $3!="Running")) c++} END{print c+0}')
  [ "${notready:-}" = "0" ] && ok "all $ACS_NS pods ready" || bad "${notready:-?} pod(s) not ready in $ACS_NS"
  local coll exp
  coll=$(oc get pods -n "$ACS_NS" --no-headers 2>/dev/null | grep -c '^collector-')
  exp=$(oc get nodes --no-headers 2>/dev/null | wc -l | tr -d ' ')
  [ "$coll" = "$exp" ] && ok "collector on all $exp nodes" || warn "collector on $coll of $exp nodes"
}

# --------------------------------------------------------------- T-06 ------
# A GPU node's modality: its nvidia.com/gpu.workload.config label, else the
# ClusterPolicy's default (sandboxWorkloads.defaultWorkload when sandbox
# workloads are on, container otherwise). compliant-dev-workload0 sets
# vm-passthrough as the default and labels no node.
gpu_mode() {
  local m; m=$(jp node "$1" "" '{.metadata.labels.nvidia\.com/gpu\.workload\.config}')
  if [ -z "$m" ]; then
    local sb; sb=$(oc get clusterpolicy -o jsonpath='{.items[0].spec.sandboxWorkloads.enabled}/{.items[0].spec.sandboxWorkloads.defaultWorkload}' 2>/dev/null)
    case "$sb" in true/?*) m=${sb#true/} ;; *) m=container ;; esac
  fi
  echo "$m"
}

run_t06() {
  hdr "T-06  GPU container modality"
  local found=0
  for n in $(oc get nodes -o name 2>/dev/null | sed 's|node/||'); do
    local mode cap
    cap=$(jp node "$n" "" '{.status.capacity.nvidia\.com/gpu}')
    [ -z "$cap" ] && continue           # no GPUs on this node at all
    mode=$(gpu_mode "$n")
    [ "$mode" != "container" ] && continue
    found=1
    local alloc; alloc=$(jp node "$n" "" '{.status.allocatable.nvidia\.com/gpu}')
    [ -n "$alloc" ] && [ "$alloc" != "0" ] \
      && ok "$n advertises nvidia.com/gpu=$alloc" \
      || bad "$n in container mode but advertises nvidia.com/gpu='$alloc'"
    local p; p=$(pods_on "$GPU_NS" "$n")
    if has_line "$p" 'nvidia-driver-daemonset.*Running'; then
      ok "$n host NVIDIA driver running"
    else
      bad "$n container mode but no driver daemonset Running"
    fi
  done
  [ "$found" = "0" ] && skip "no node currently in container modality"
}

# --------------------------------------------------------------- T-07 ------
run_t07() {
  hdr "T-07  GPU VM-passthrough modality"
  local found=0 seen=""
  for n in $(oc get nodes -o name 2>/dev/null | sed 's|node/||'); do
    [ -z "$(jp node "$n" "" '{.metadata.labels.nvidia\.com/gpu\.present}')" ] && continue
    local mode; mode=$(gpu_mode "$n")
    [ "$mode" != "vm-passthrough" ] && continue
    found=1
    # The sandbox device plugin advertises the card under its model name
    # (nvidia.com/GH100_H100_SXM5_80GB on jetty). Read it from the node unless
    # DEVICE_RESOURCE pins one, so other GPU models do not fail falsely.
    local res
    res=$(oc get node "$n" -o json 2>/dev/null | python3 -c '
import json, os, sys
a = json.load(sys.stdin)["status"].get("allocatable", {})
want = os.environ.get("DEVICE_RESOURCE")
for k, v in a.items():
    if k.startswith("nvidia.com/") and k != "nvidia.com/gpu" and (not want or k == want):
        print(k + "=" + v)')
    if [ -z "$res" ]; then
      bad "$n in vm-passthrough but advertises no device resource${DEVICE_RESOURCE:+ $DEVICE_RESOURCE}"
    fi
    local r
    for r in $res; do
      [ "${r#*=}" != "0" ] && ok "$n advertises $r" || bad "$n in vm-passthrough but advertises $r"
      case " $seen " in *" ${r%%=*} "*) ;; *) seen="$seen ${r%%=*}" ;; esac
    done
    local p; p=$(pods_on "$GPU_NS" "$n")
    if has_line "$p" 'nvidia-vfio-manager.*Running'; then
      ok "$n vfio-manager running"
    else
      bad "$n no vfio-manager Running"
    fi
    if has_line "$p" 'nvidia-driver-daemonset'; then
      bad "$n host driver still present — it must NOT claim the GPU in passthrough mode"
    else
      ok "$n host driver absent (correct)"
    fi
    # The operator binds the cards to vfio-pci, but QEMU also needs the
    # vfio_iommu_type1 backend, which comes from a NodePool MachineConfig
    # (oac-apps #272), not the operator. Without it the node still
    # advertises its GPUs and only a VM's start fails.
    local probe; probe=$(node_probe "$n")
    case "$(printf '%s\n' "$probe" | sed -n 's/^VFIO_IOMMU_TYPE1=//p')" in
      1) ok "$n vfio_iommu_type1 loaded" ;;
      0) bad "$n vfio_iommu_type1 NOT loaded — GPU VMs will not start (oac-apps #272)" ;;
      *) bad "$n could not run the node probe for vfio_iommu_type1" ;;
    esac
  done
  [ "$found" = "0" ] && { skip "no node currently in vm-passthrough modality"; return; }

  # permittedHostDevices must be present on BOTH the manager and the managed CR.
  # PATH GOTCHA: on hco.kubevirt.io/v1 this lives under spec.virtualization.
  # The v1beta1 top-level path returns empty on a v1 object and makes a correct
  # config look missing. Check both so a version bump cannot silently fool us.
  local hco kv
  hco=$(jp hyperconverged kubevirt-hyperconverged openshift-cnv '{.spec.virtualization.permittedHostDevices.pciHostDevices[*].resourceName}')
  [ -z "$hco" ] && hco=$(jp hyperconverged kubevirt-hyperconverged openshift-cnv '{.spec.permittedHostDevices.pciHostDevices[*].resourceName}')
  kv=$(jp kubevirt kubevirt-kubevirt-hyperconverged openshift-cnv '{.spec.configuration.permittedHostDevices.pciHostDevices[*].resourceName}')
  for r in $seen; do
    case "$hco" in *"$r"*) ok "HCO permits $r" ;;
      *) bad "HCO does NOT permit $r (got '$hco')" ;; esac
    case "$kv" in *"$r"*) ok "KubeVirt CR permits $r" ;;
      *) bad "KubeVirt CR does NOT permit $r (got '$kv') — HCO propagation broken" ;; esac
  done

  # Each running VM's libvirt domain must be persistent. If a VM's start
  # outlasts virt-handler's SyncVMI timeout, virt-handler signals deletion
  # and the launcher undefines the just-started domain; the VM keeps
  # running but every
  # later disk hot-plug fails, e.g. a KubeVirt hosted cluster's new PVCs
  # (andalusia, 2026-11-23; runbook 4.8). Read-only: virsh dominfo.
  local ns vm pod pers
  while read -r ns vm; do
    [ -n "$vm" ] || continue
    pod=$(oc get pods -n "$ns" -l "kubevirt.io/created-by=$(jp vmi "$vm" "$ns" '{.metadata.uid}')" \
      -o jsonpath='{.items[?(@.status.phase=="Running")].metadata.name}' 2>/dev/null | awk '{print $1}')
    [ -n "$pod" ] || { warn "VM $ns/$vm: no running virt-launcher found"; continue; }
    pers=$(oc exec -n "$ns" "$pod" -c compute -- sh -c \
      'virsh -c "qemu+unix:///session?socket=/var/run/libvirt/virtqemud-sock" dominfo 1 2>/dev/null' \
      2>/dev/null | awk '/^Persistent:/{print $2}')
    case "$pers" in
      yes) ok "VM $ns/$vm: libvirt domain persistent" ;;
      no)  bad "VM $ns/$vm: libvirt domain transient — disk hot-plug will fail; re-define it (runbook 4.8)" ;;
      *)   warn "VM $ns/$vm: could not read the domain's persistence" ;;
    esac
  done < <(oc get vmi -A -o jsonpath='{range .items[?(@.status.phase=="Running")]}{.metadata.namespace}{" "}{.metadata.name}{"\n"}{end}' 2>/dev/null)
}

# --------------------------------------------------------------- T-10 ------
run_t10() {
  hdr "T-10  Registry allowlist sanity"
  local allowed
  allowed=$(jp image.config.openshift.io cluster "" '{.spec.registrySources.allowedRegistries[*]}')
  # Allowlist entries may be scoped by path (quay.io/openshift-release-dev,
  # docker.io/portworx), so compare whole image references, not hostnames.
  # docker.io/<name> is docker.io/library/<name>.
  local images inuse
  images=$(oc get pods -A -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.image}{"\n"}{end}{range .spec.initContainers[*]}{.image}{"\n"}{end}{end}' 2>/dev/null \
          | grep -v '^$' | sort -u)
  inuse=$(echo "$images" | sed 's|/.*||' | sort -u)
  info "registries in use: $(echo "$inuse" | tr '\n' ' ')"
  if [ -z "$allowed" ]; then
    warn "allowedRegistries is UNSET (compliance check ocp-allowed-registries FAILs)"
    info "Before setting it, every registry above must be included — a missing"
    info "entry causes cluster-wide ImagePullBackOff and reboots all nodes."
    return
  fi
  info "allowlist: $allowed"
  local bad_imgs
  bad_imgs=$(echo "$images" | python3 -c '
import sys
allowed = sys.argv[1].split()
for img in sys.stdin.read().split():
    ref = img
    parts = ref.split("/")
    if parts[0] == "docker.io" and len(parts) == 2:
        ref = "docker.io/library/" + parts[1]
    ok = any(ref == a or ref.startswith(a + "/") or ref.startswith(a + ":") or ref.startswith(a + "@") for a in allowed)
    if not ok: print(img)' "$allowed")
  if [ -z "$bad_imgs" ]; then
    ok "every image in use ($(echo "$images" | wc -l | tr -d ' ')) matches an allowlist entry"
  else
    # An image whose entry in image-fips-accepted.txt starts "blocked" is
    # refused by this very allowlist and never runs (a Pending pod in
    # ImagePullBackOff): a recorded decision, so a WARN carrying its reason.
    local reason
    while read -r i; do
      reason=$(python3 - "$i" "${IMAGE_FIPS_ACCEPTED:-}" <<'PY'
import sys
img, f = sys.argv[1], sys.argv[2]
try:
    for line in open(f):
        if line.startswith("#") or not line.strip():
            continue
        name, _, why = line.strip().partition(" ")
        why = why.strip()
        if why.startswith("blocked") and (img == name or img.startswith(name + "/") or img.startswith(name + ":") or img.startswith(name + "@")):
            print(why); break
except OSError:
    pass
PY
)
      if [ -n "$reason" ]; then warn "in use but not allowlisted, and blocked by it: $i; accepted: $reason"
      else bad "IN USE BUT NOT ALLOWLISTED: $i"; fi
    done <<< "$bad_imgs"
  fi
}

# --------------------------------------------------------------- T-11 ------
run_t11() {
  hdr "T-11  SCC capability exceptions are known"
  # This check fails purely because of NVIDIA, KubeVirt and OpenShift Pipelines
  # (PRIVILEGED-WORKLOADS.md #10). Track the set so a
  # NEW privileged SCC cannot appear unnoticed.
  local offenders
  offenders=$(oc get scc -o json 2>/dev/null | python3 -c "
import json,sys,re
d=json.load(sys.stdin)
rx=re.compile(r'^privileged\$|^hostnetwork-v2\$|^restricted-v2\$|^restricted-v3\$|^nonroot-v2\$|^insights-runtime-extractor-scc|^nested-container\$')
print('\n'.join(sorted(s['metadata']['name'] for s in d['items']
      if s.get('allowedCapabilities') and not rx.match(s['metadata']['name']))))")
  local n; n=$(echo "$offenders" | grep -c . )
  info "SCCs with allowedCapabilities outside the default allowlist: $n"
  local unexpected=0
  for s in $offenders; do
    case "$s" in
      nvidia-*|kubevirt-controller|pipelines-scc) ;;
      *) bad "unexpected privileged SCC: $s"; unexpected=$((unexpected+1)) ;;
    esac
  done
  [ "$unexpected" = "0" ] && ok "all $n are the known NVIDIA/KubeVirt/Pipelines set (expected, documented)"
}

# --------------------------------------------------------------- T-12 ------
run_t12() {
  hdr "T-12  GPU modality switch is a delegated, constrained permission"
  if ! oc get clusterrole gpu-modality-switcher >/dev/null 2>&1; then
    skip "gpu-modality-switcher ClusterRole not present (manifests/08 not applied)"
    return
  fi
  # SubjectAccessReview, not `oc auth can-i --as` — the latter returns
  # misleading "no" answers for impersonated group membership.
  _sar() {
    cat <<EOF | oc create -f - -o jsonpath='{.status.allowed}' 2>/dev/null
apiVersion: authorization.k8s.io/v1
kind: SubjectAccessReview
spec:
  user: gpu-switch-probe
  groups: ["gpu-switchers", "system:authenticated"]
  resourceAttributes:
    verb: $1
    resource: nodes
    ${2:+name: $2}
EOF
  }
  local gpu_nodes master
  gpu_nodes=$(oc get clusterrole gpu-modality-switcher \
    -o jsonpath='{.rules[?(@.resourceNames)].resourceNames[*]}' 2>/dev/null)
  [ -n "$gpu_nodes" ] && ok "write scoped to: $gpu_nodes" || bad "no resourceNames scoping — role can patch ANY node"

  for n in $gpu_nodes; do
    [ "$(_sar patch "$n")" = "true" ] && ok "can patch $n" || bad "cannot patch $n (role broken)"
  done
  master=$(oc get nodes -l node-role.kubernetes.io/master -o name 2>/dev/null | head -1 | sed 's|node/||')
  if [ -n "$master" ]; then
    [ "$(_sar patch "$master")" = "true" ] \
      && bad "can patch master $master — scoping has leaked" \
      || ok "cannot patch master $master"
  fi
  [ "$(_sar delete)" = "true" ] && bad "can delete nodes" || ok "cannot delete nodes"

  # The admission policy is what stops a holder cordoning or relabelling.
  if oc get validatingadmissionpolicy gpu-modality-switch-guard >/dev/null 2>&1; then
    local mode
    mode=$(oc get validatingadmissionpolicybinding gpu-modality-switch-guard \
             -o jsonpath='{.spec.validationActions}' 2>/dev/null)
    case "$mode" in
      *Deny*) ok "admission policy ENFORCING ($mode)" ;;
      *)      warn "admission policy present but NOT enforcing ($mode)"
              info "Expected until an identity provider exists. Switch to [\"Deny\"] after that." ;;
    esac
  else
    bad "ValidatingAdmissionPolicy missing — RBAC alone cannot stop cordon/relabel"
  fi
}

# --------------------------------------------------------------- T-13 ------
run_t13() {
  hdr "T-13  Storage traffic is encrypted (NFS over TLS)"
  info "No scanner checks this: the Compliance Operator does not inspect CSI"
  info "mount options, so a regression here is invisible to ocp4-moderate."
  info "800-171 3.13.8 / SC-8. Detail: NFS-TLS.md"

  local ns=nfs-tls

  # 1. the daemon that answers the kernel's handshake upcall
  if ! oc get ds tlshd -n "$ns" >/dev/null 2>&1; then
    # nfs-tls goes only to Portworx clusters (FlashBlade NFS); elsewhere
    # there is no NFS to encrypt. Needs HUB_KUBECONFIG to tell.
    local pwx
    pwx=$(hub_oc get managedcluster "$CLUSTER" -o jsonpath='{.metadata.labels.massopen\.cloud/feature-portworx}' 2>/dev/null)
    if hub_oc get managedcluster "$CLUSTER" >/dev/null 2>&1 && [ "$pwx" != true ]; then
      skip "not a Portworx cluster (no massopen.cloud/feature-portworx on the hub): no FlashBlade NFS, so no tlshd"
      return
    fi
    warn "tlshd DaemonSet absent in $ns — NFS over TLS is not deployed"
    info "Any mount with xprtsec=tls then fails: 'mount.nfs: No such process'"
    return
  fi
  local want have
  want=$(jp daemonset tlshd "$ns" '{.status.desiredNumberScheduled}')
  have=$(jp daemonset tlshd "$ns" '{.status.numberReady}')
  if [ -n "$want" ] && [ "${want:-0}" -gt 0 ] && [ "$want" = "$have" ]; then
    ok "tlshd Ready on $have/$want node(s)"
  else
    bad "tlshd not Ready: ${have:-0}/${want:-0} — TLS mounts will fail"
  fi

  # 2. every NFS StorageClass asks for it (jetty: nfs-over-tls; hubs:
  #    pure-fb-nfsv4). NFS here means nfsvers in mountOptions, or Portworx's
  #    pure_file backend. A cleartext class is FAIL: anything can use it.
  local scs line name mo nfs_scs=0
  scs=$(oc get sc -o jsonpath='{range .items[*]}{.metadata.name}|{.mountOptions}|{.parameters.backend}{"\n"}{end}' 2>/dev/null)
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    name=${line%%|*}; mo=$(echo "$line" | cut -d'|' -f2)
    case "$mo|${line##*|}" in *nfsvers*|*"|pure_file") ;; *) continue ;; esac
    nfs_scs=$((nfs_scs+1))
    case "$mo" in
      *xprtsec=tls*) ok "StorageClass $name requests xprtsec=tls" ;;
      *)             bad "StorageClass $name is NFS without xprtsec=tls (mountOptions: ${mo:-none})" ;;
    esac
  done <<< "$scs"
  [ "$nfs_scs" = 0 ] && bad "no NFS StorageClass found"

  # 3. what is actually mounted, per worker. Cleartext mounts are EXPECTED
  #    until existing PVCs are migrated -- mountOptions are immutable, so
  #    volumes on pure-fb-nfsv4 cannot be upgraded in place. Report the ratio
  #    rather than failing on it.
  # ALL nodes, not just workers. This originally polled workers only, matching
  # a tlshd DaemonSet that was scoped the same way -- and both were wrong. The
  # Compliance Operator's result-server pods schedule onto masters and mount
  # NFS there, so a worker-only check cannot see cleartext (or broken) mounts
  # on the control plane. That is precisely the failure it missed once.
  local nodes tot_tls=0 tot_clear=0
  nodes=$(oc get nodes -o name 2>/dev/null | sed 's|node/||')
  for n in $nodes; do
    local out
    out=$(oc debug "node/$n" -n default --quiet -- chroot /host /bin/bash -c \
      'printf "%s|%s" "$(grep -c "xprtsec=tls" /proc/mounts)" \
        "$(grep " nfs4\? " /proc/mounts | grep -vc xprtsec)"' 2>/dev/null | tr -d '\r')
    case "$out" in
      *"|"*) ;;
      *) warn "$n  could not read /proc/mounts"; continue ;;
    esac
    local tls="${out%%|*}" clear="${out##*|}"
    tot_tls=$((tot_tls + ${tls:-0})); tot_clear=$((tot_clear + ${clear:-0}))
    info "$n  tls=$tls cleartext=$clear"
  done
  if [ "$tot_tls" -gt 0 ]; then
    ok "$tot_tls NFS mount(s) carrying xprtsec=tls"
  else
    warn "no TLS-backed NFS mounts in use yet"
    info "tlshd is ready, but nothing is consuming nfs-over-tls."
  fi
  if [ "$tot_clear" -gt 0 ]; then
    warn "$tot_clear NFS mount(s) still CLEARTEXT (sec=sys, no xprtsec)"
    info "Expected until PVCs are migrated: mountOptions are immutable, so"
    info "volumes on pure-fb-nfsv4 need a new claim on nfs-over-tls and a copy."
  else
    ok "no cleartext NFS mounts remain"
  fi
}

# --------------------------------------------------------------- T-14 ------
# A backup job that silently stops working looks exactly like one that works,
# until the day you need it. No scanner checks for etcd backups at all.
run_t14() {
  hdr "T-14  etcd backups are running (CP-9)"
  local ns=etcd-backup
  if is_hosted; then
    # A hosted cluster's etcd runs on the hub, in $HCP_NS. Look there for
    # anything that backs it up: a CronJob in that namespace, or one in the
    # hub's etcd-backup namespace naming this cluster.
    if [ -z "${HUB_KUBECONFIG:-}" ]; then
      skip "hosted cluster: etcd runs on the hub; set HUB_KUBECONFIG to check its backups"; return
    fi
    # The etcd-backup chart's hostedClusters: CronJob etcd-backup-<cluster>
    # in the hub's etcd-backup namespace.
    local cj="etcd-backup-$CLUSTER" newest age_h
    if ! hub_oc get cronjob "$cj" -n "$ns" >/dev/null 2>&1; then
      bad "no backup of this cluster's etcd on the hub: no CronJob $ns/$cj (etcd in $HCP_NS; list the cluster in the etcd-backup chart's hostedClusters)"
      return
    fi
    ok "hub CronJob $ns/$cj ($(hub_oc get cronjob "$cj" -n "$ns" -o jsonpath='{.spec.schedule}'))"
    newest=$(hub_oc get jobs -n "$ns" -o jsonpath='{range .items[?(@.status.succeeded==1)]}{.metadata.name}{" "}{.status.completionTime}{"\n"}{end}' 2>/dev/null \
      | awk -v p="$cj" 'index($1, p)==1 {print $2}' | sort | tail -1)
    if [ -z "$newest" ]; then bad "no successful backup of this cluster's etcd on record"; return; fi
    age_h=$(python3 -c "
import datetime
t=datetime.datetime.strptime('$newest','%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=datetime.timezone.utc)
print(int((datetime.datetime.now(datetime.timezone.utc)-t).total_seconds()//3600))")
    [ "$age_h" -le "$BACKUP_MAX_AGE_HOURS" ] \
      && ok "newest successful backup ${age_h}h old (<= ${BACKUP_MAX_AGE_HOURS}h)" \
      || bad "newest successful backup ${age_h}h old (> ${BACKUP_MAX_AGE_HOURS}h) — backups have stopped"
    local pv rp
    pv=$(hub_oc get pvc "$cj" -n "$ns" -o jsonpath='{.spec.volumeName}' 2>/dev/null)
    rp=$(hub_oc get pv "$pv" -o jsonpath='{.spec.persistentVolumeReclaimPolicy}' 2>/dev/null)
    [ "$rp" = Retain ] && ok "backup PV reclaim policy Retain" \
      || bad "backup PV ${pv:-?} reclaim policy '${rp:-?}' — deleting the PVC deletes the backups (patch it to Retain)"
    return
  fi
  if ! oc get cronjob etcd-backup -n "$ns" >/dev/null 2>&1; then
    bad "no etcd-backup CronJob in $ns — etcd is not being backed up"
    info "See manifests/15-etcd-backup.yaml"
    return
  fi
  [ "$(jp cronjob etcd-backup "$ns" '{.spec.suspend}')" = "true" ] \
    && warn "CronJob etcd-backup is SUSPENDED" || ok "CronJob etcd-backup active ($(jp cronjob etcd-backup "$ns" '{.spec.schedule}'))"

  # Newest SUCCESSFUL job of any origin. Not .status.lastSuccessfulTime: a
  # manual `oc create job --from=cronjob/...` run does not update it.
  local newest age_h
  # Only the hub's own: hosted clusters' backups run in this namespace too.
  # `oc create job --from=cronjob/etcd-backup` sets the same owner.
  newest=$(oc get jobs -n "$ns" -o jsonpath='{range .items[?(@.status.succeeded==1)]}{.metadata.ownerReferences[0].name}{" "}{.status.completionTime}{"\n"}{end}' 2>/dev/null | awk '$1=="etcd-backup"{print $2}' | sort | tail -1)
  if [ -z "$newest" ]; then
    bad "no successful backup job on record"
    return
  fi
  age_h=$(python3 -c "
import datetime
t=datetime.datetime.strptime('$newest','%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=datetime.timezone.utc)
print(int((datetime.datetime.now(datetime.timezone.utc)-t).total_seconds()//3600))")
  [ "$age_h" -le "$BACKUP_MAX_AGE_HOURS" ] \
    && ok "newest successful backup ${age_h}h old (<= ${BACKUP_MAX_AGE_HOURS}h)" \
    || bad "newest successful backup ${age_h}h old (> ${BACKUP_MAX_AGE_HOURS}h) — backups have stopped"

  local failed
  failed=$(oc get jobs -n "$ns" -o jsonpath='{range .items[?(@.status.failed)]}{.metadata.ownerReferences[0].name}{"\n"}{end}' 2>/dev/null | grep -c '^etcd-backup$' || true)
  [ "${failed:-0}" -gt 0 ] && warn "$failed failed backup job(s) retained — check: oc get jobs -n $ns" \
    || true

  # The job pins the release's cli image by digest; after an upgrade it must
  # be refreshed (missed after 4.22.16 — found by the restore rehearsal work).
  # The old image still runs, so WARN: drift, not breakage.
  local img cur
  img=$(jp cronjob etcd-backup "$ns" '{.spec.jobTemplate.spec.template.spec.containers[0].image}')
  cur=$(oc adm release info --image-for=cli 2>/dev/null)
  if [ -z "$cur" ]; then
    warn "could not resolve the current release's cli image to compare"
  elif [ "$img" = "$cur" ]; then
    ok "backup job image is the current release's cli image"
  else
    warn "backup job image is not the current release's cli — refresh the digest in manifests/15-etcd-backup.yaml, or the etcd-backup chart's values"
    info "job: ${img##*@}"; info "now: ${cur##*@}"
  fi

  local reclaim pv
  pv=$(jp pvc etcd-backup "$ns" '{.spec.volumeName}')
  reclaim=$(jp pv "$pv" "" '{.spec.persistentVolumeReclaimPolicy}')
  [ "$reclaim" = "Retain" ] && ok "backup PV reclaim policy Retain" \
    || bad "backup PV reclaim policy is '$reclaim' — one 'oc delete pvc' destroys every backup"
}

# --------------------------------------------------------------- T-15 ------
# What TLS the cluster actually offers, measured by handshake. The TLS
# profile is unset (Intermediate), which on paper allows ChaCha20 and CBC;
# FIPS mode strips them. The compliance TLS checks read configuration, so
# only a handshake shows the effective posture — and catches a regression
# (a non-FIPS node, a profile edit) that config checks would not.
# Probing logic: ../lib/tls-probe.py. Node addresses are used, not printed.
run_t15() {
  hdr "T-15  Effective TLS: 1.2+ with AEAD only (SP 800-52r2)"
  local targets=() api con oa n ip
  api=$(oc whoami --show-server | sed 's|^https://||')
  targets+=("api-server=$api")
  con=$(jp route console openshift-console '{.spec.host}');        [ -n "$con" ] && targets+=("ingress(console)=$con:443")
  oa=$(jp route oauth-openshift openshift-authentication '{.spec.host}'); [ -n "$oa" ] && targets+=("oauth=$oa:443")
  for n in $(oc get nodes -o jsonpath='{.items[*].metadata.name}'); do
    ip=$(jp node "$n" "" '{.status.addresses[?(@.type=="InternalIP")].address}')
    [ -n "$ip" ] && targets+=("kubelet/$n=$ip:10250")
  done

  local out
  out=$(python3 "$VERIFY_LIB_DIR/tls-probe.py" "${targets[@]}")
  [ -n "$out" ] || { bad "TLS probe produced no output"; return; }

  # A target this machine cannot connect to at all (a VPN that does not route
  # the node subnet) is probed again from a hub node, which can. The hub
  # node's FIPS client cannot offer TLS 1.0/1.1, ChaCha20 or static RSA, so
  # those four stay ERROR and the target WARNs: TLS 1.3, 1.2 GCM and CBC are
  # proven, the rest are not. Needs HUB_KUBECONFIG; without it, or if the
  # hub probe fails, the direct result stands.
  local unreach="" via="" hubnode hubargs="" hubout t b64
  unreach=$(printf '%s\n' "$out" | awk -F'\t' '
    $2=="tls13" && $3=="ERROR" {a[$1]=1}
    $2=="tls12-gcm" && $3=="ERROR" {b[$1]=1}
    END {for (k in a) if (b[k]) print k}')
  if [ -n "$unreach" ] && [ -n "${HUB_KUBECONFIG:-}" ]; then
    for t in "${targets[@]}"; do
      printf '%s\n' "$unreach" | grep -qxF "${t%%=*}" && hubargs="$hubargs '$t'"
    done
    hubnode=$(hub_oc get nodes -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
    if [ -n "$hubargs" ] && [ -n "$hubnode" ]; then
      b64=$(base64 < "$VERIFY_LIB_DIR/tls-probe.py" | tr -d '\n')
      hubout=$(hub_oc debug "node/$hubnode" -n default --quiet -- chroot /host sh -c \
        "echo $b64 | base64 -d > /tmp/tls-probe.py; python3 /tmp/tls-probe.py $hubargs; rm -f /tmp/tls-probe.py" \
        2>/dev/null | tr -d '\r')
      if printf '%s\n' "$hubout" | grep -q "$(printf '\ttls13\t')"; then
        out=$(printf '%s\n' "$out" | UNREACH="$unreach" awk -F'\t' 'BEGIN{n=split(ENVIRON["UNREACH"],a,"\n"); for(i=1;i<=n;i++) skip[a[i]]=1} !($1 in skip)')
        out=$(printf '%s\n%s\n' "$out" "$hubout")
        via="$unreach"
      fi
    fi
  fi

  local name probe result detail fails errs
  for name in $(printf '%s\n' "$out" | cut -f1 | sort -u); do
    fails=""; errs=""
    while IFS=$'\t' read -r _ probe result detail; do
      case "$probe:$result" in
        tls13:ACCEPTED|tls12-gcm:ACCEPTED) ;;
        # A KubeVirt worker's address is on its hypervisor's pod network,
        # which this machine cannot reach: no handshake is not a TLS fault.
        # Probed from a pod on the hypervisor instead (runbook 4.8).
        tls13:ERROR|tls12-gcm:ERROR)
          case "$name" in kubelet/*) errs="$errs $probe" ;; *) fails="$fails $probe($result)" ;; esac ;;
        tls13:*|tls12-gcm:*)   fails="$fails $probe($result)" ;;
        *:REFUSED) ;;
        *:ACCEPTED)            fails="$fails $probe(ACCEPTED: $detail)" ;;
        *)                     errs="$errs $probe" ;;
      esac
    done < <(printf '%s\n' "$out" | awk -F'\t' -v n="$name" '$1==n')
    if [ -n "$fails" ]; then bad "$name:$fails"
    elif [ -n "$errs" ] && [[ "$name" == kubelet/* ]] && kubevirt_kubelet_tls "${name#kubelet/}"; then :
    elif [ -n "$errs" ] && printf '%s\n' "$via" | grep -qxF "$name"; then
      warn "$name: TLS 1.3, 1.2 GCM accepted and CBC refused, probed from a hub node because this machine cannot reach it; not provable from there:$errs (its FIPS client cannot offer them)"
    elif [ -n "$errs" ]; then warn "$name: could not probe$errs"
    else ok "$name: TLS 1.3 + 1.2 AES-GCM only (1.0/1.1, CBC, ChaCha20, static RSA refused)"
    fi
  done
}

# A KubeVirt worker's kubelet is only reachable from its hypervisor's pod
# network, so probe it from a pod in the hosted cluster's infra namespace
# there. The hypervisor's kubeconfig: INFRA_KUBECONFIG, else
# ~/kubeadmin-<name> after the hub's infraKubeConfigSecret
# (<name>-kubeconfig). Returns 1, leaving the WARN, when it cannot probe.
kubevirt_kubelet_tls() {
  local node=$1 pid ins sec ikc ip out
  pid=$(jp node "$node" "" '{.spec.providerID}')
  case "$pid" in kubevirt://*) ;; *) return 1 ;; esac
  ins=$(hub_oc get hostedcluster -A -o jsonpath="{range .items[?(@.metadata.name==\"$CLUSTER\")]}{.spec.platform.kubevirt.credentials.infraNamespace}{end}" 2>/dev/null)
  sec=$(hub_oc get hostedcluster -A -o jsonpath="{range .items[?(@.metadata.name==\"$CLUSTER\")]}{.spec.platform.kubevirt.credentials.infraKubeConfigSecret.name}{end}" 2>/dev/null)
  ikc=${INFRA_KUBECONFIG:-${sec:+$HOME/kubeadmin-${sec%-kubeconfig}}}
  [ -n "$ins" ] && [ -n "$ikc" ] && [ -r "$ikc" ] || return 1
  ip=$(jp node "$node" "" '{.status.addresses[?(@.type=="InternalIP")].address}')
  out=$(KUBECONFIG="$ikc" oc run "verify-tls-$$" -n "$ins" --rm -i --restart=Never --quiet \
    --image=registry.access.redhat.com/ubi9/ubi:latest --command -- sh -c '
      t() { openssl s_client -brief -connect "$1:10250" $2 </dev/null 2>&1 | grep -q "CONNECTION ESTABLISHED" && echo ACCEPTED || echo REFUSED; }
      echo "tls13 $(t "$0" -tls1_3)"
      echo "tls12-gcm $(t "$0" "-tls1_2 -cipher ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-AES256-GCM-SHA384")"
      echo "tls12-cbc $(t "$0" "-tls1_2 -cipher ECDHE-RSA-AES128-SHA256:ECDHE-ECDSA-AES128-SHA256:ECDHE-RSA-AES128-SHA:ECDHE-ECDSA-AES128-SHA")"
    ' "$ip" 2>/dev/null)
  case "$out" in *"tls13 "*) ;; *) return 1 ;; esac
  if [[ "$out" == *"tls13 ACCEPTED"* && "$out" == *"tls12-gcm ACCEPTED"* && "$out" == *"tls12-cbc REFUSED"* ]]; then
    ok "kubelet/$node: TLS 1.3 + 1.2 AES-GCM, CBC refused (probed from $ins on the hypervisor)"
  else
    bad "kubelet/$node: $(echo $out) (probed from $ins on the hypervisor)"
  fi
}

# --------------------------------------------------------------- T-16 ------
# File integrity monitoring (SI-7). The two compliance rules only check that
# a FileIntegrity object and its PrometheusRule EXIST; this checks AIDE is
# actually running and clean on every node. A Failed node means a watched
# file under /boot, /root, /usr or /etc changed since the baseline -- an
# intended change (GPU modality switch, manual fix) needs a re-init, anything
# else needs investigating. Manifest: manifests/20-file-integrity.yaml.
run_t16() {
  hdr "T-16  File integrity monitoring on every node (SI-7)"
  local ns=openshift-file-integrity phase nodes n res bad_nodes=""
  phase=$(jp fileintegrity all-nodes "$ns" '{.status.phase}')
  if [ -z "$phase" ]; then
    bad "no FileIntegrity 'all-nodes' in $ns — no file integrity monitoring"
    return
  fi
  [ "$phase" = Active ] && ok "FileIntegrity all-nodes Active" || bad "FileIntegrity all-nodes phase '$phase'"
  nodes=$(oc get nodes -o jsonpath='{.items[*].metadata.name}')
  for n in $nodes; do
    res=$(oc get fileintegritynodestatuses -n "$ns" -o jsonpath="{.items[?(@.nodeName==\"$n\")].lastResult.condition}" 2>/dev/null)
    case "$res" in
      Succeeded) ;;
      "")        bad_nodes="$bad_nodes $n(no-result)" ;;
      *)         bad_nodes="$bad_nodes $n($res)" ;;
    esac
  done
  [ -z "$bad_nodes" ] && ok "AIDE clean on all $(echo $nodes | wc -w | tr -d ' ') nodes" \
    || bad "AIDE not clean:$bad_nodes — oc get fileintegritynodestatuses -n $ns"
  jp prometheusrule file-integrity "$ns" '{.metadata.name}' | grep -q . \
    && ok "alert rule file-integrity present (NB: Alertmanager has no receiver yet)" \
    || bad "PrometheusRule file-integrity missing"
}

# --------------------------------------------------------------- T-17 ------
# No GPU claimed (billing). GPUs on MOC are charged while claimed by user
# pods, so any claim -- or anything that could claim one later (a template
# scaled to zero, a CronJob, a VM with a GPU) -- FAILs unless its namespace
# is listed in GPU_CLAIM_ALLOW_NS (regex), which downgrades it to WARN
# (on compliant-dev-workload0 it defaults to andalusia's namespace).
# Also cross-checks each GPU node's own allocation count.
# Logic: ../lib/gpu-claims.py.
run_t17() {
  hdr "T-17  No GPU claimed or requested (billing)"
  local d pods wl vms out n alloc
  d=$(mktemp -d); pods="$d/pods.json"; wl="$d/wl.json"; vms="$d/vms.json"
  oc get pods -A -o json > "$pods" 2>"$d/err" \
    && oc get deploy,sts,ds,rs,job,cronjob -A -o json > "$wl" 2>"$d/err" \
    || { bad "could not list pods/workloads: $(lerr "$d")"; rm -rf "$d"; return; }
  oc get vm,vmi -A -o json > "$vms" 2>/dev/null || echo '{"items":[]}' > "$vms"

  out=$(python3 "$VERIFY_LIB_DIR/gpu-claims.py" "$pods" "$wl" "$vms" "${GPU_CLAIM_ALLOW_NS:-}")
  # GPUs held per node by running pods in allowed namespaces, "node count".
  local allowed
  allowed=$(python3 - "$pods" "${GPU_CLAIM_ALLOW_NS:-}" <<'PY'
import json, re, sys
allow = re.compile(sys.argv[2]) if sys.argv[2] else None
held = {}
for p in json.load(open(sys.argv[1]))["items"]:
    if not allow or p["status"].get("phase") != "Running" \
            or not allow.search(p["metadata"]["namespace"]):
        continue
    for c in p["spec"].get("containers", []):
        for r, v in c.get("resources", {}).get("requests", {}).items():
            if r.startswith("nvidia.com/"):
                n = p["spec"].get("nodeName", "-")
                held[n] = held.get(n, 0) + int(v)
for n, v in held.items():
    print(n, v)
PY
)
  rm -rf "$d"
  if [ -z "$out" ]; then
    ok "no pod, workload template or VM requests a GPU"
  else
    while IFS=$'\t' read -r lvl what detail; do
      case "$lvl" in
        FAIL) bad "GPU requested: $what — $detail" ;;
        *)    warn "GPU requested (allowed/transient): $what — $detail" ;;
      esac
    done <<< "$out"
  fi

  # The nodes' own view: allocated nvidia.com/* per GPU node, from kubelet's
  # accounting (describe), independent of the pod scan above. A node whose
  # whole allocation is held by allowed namespaces' pods WARNs, not FAILs.
  local total mine
  for n in $(oc get nodes -l nvidia.com/gpu.present=true -o jsonpath='{.items[*].metadata.name}' 2>/dev/null); do
    alloc=$(oc describe node "$n" 2>/dev/null | sed -n '/Allocated resources/,/Events/p' \
      | awk '$1 ~ /^nvidia\.com\// && $2 != "0" {printf "%s=%s ", $1, $2}')
    if [ -z "$alloc" ]; then ok "$n: 0 GPUs allocated"; continue; fi
    total=$(printf '%s' "$alloc" | tr ' ' '\n' | awk -F= 'NF==2{s+=$2} END{print s+0}')
    mine=$(printf '%s\n' "$allowed" | awk -v n="$n" '$1==n{print $2}')
    if [ "${mine:-0}" -ge "$total" ]; then
      warn "$n: GPUs allocated, all to allowed namespaces: $alloc"
    else
      bad "$n: GPUs allocated: $alloc(${mine:-0} of them to allowed namespaces)"
    fi
  done
}

# --------------------------------------------------------------- T-18 ------
# Operators' FIPS claims. The scans in T-03 check node and cluster settings,
# not which operators are installed. Every CSV must carry
# features.operators.openshift.io/fips-compliant=true, or be listed in
# operator-fips-accepted.txt (WARN, a recorded gap); anything else FAILs.
# OLM's own packageserver ships with OpenShift and is skipped.
# Record and decisions: operator-fips-inventory.md.
OPERATOR_FIPS_ACCEPTED="${OPERATOR_FIPS_ACCEPTED:-$VERIFY_DATA_DIR/operator-fips-accepted.txt}"
run_t18() {
  hdr "T-18  Installed operators claim FIPS support"
  local d out
  d=$(mktemp -d)
  oc get csv -A -o json > "$d/csv.json" 2>"$d/err" || { bad "could not list CSVs: $(lerr "$d")"; rm -rf "$d"; return; }
  out=$(python3 - "$d/csv.json" "$OPERATOR_FIPS_ACCEPTED" <<'EOF'
import json, re, sys
items = json.load(open(sys.argv[1]))["items"]
accepted = {}
try:
    for line in open(sys.argv[2]):
        line = line.strip()
        if line and not line.startswith("#"):
            name, _, why = line.partition(" ")
            accepted[name] = why.strip()
except FileNotFoundError:
    pass
seen = {}
for c in items:
    md = c["metadata"]
    if md.get("labels", {}).get("olm.copiedFrom"):
        continue
    name = md["name"]
    if name == "packageserver":
        continue
    pkg = re.split(r"\.v?\d", name, maxsplit=1)[0]
    flag = md.get("annotations", {}).get("features.operators.openshift.io/fips-compliant", "none")
    seen[name] = (pkg, flag)
for name, (pkg, flag) in sorted(seen.items()):
    if flag == "true":
        print(f"OK\t{name}\t")
    elif pkg in accepted:
        print(f"WARN\t{name}\tflag {flag}; accepted: {accepted[pkg]}")
    else:
        print(f"FAIL\t{name}\tflag {flag}; not in the accepted list")
EOF
)
  rm -rf "$d"
  local nok=0
  while IFS=$'\t' read -r lvl name detail; do
    case "$lvl" in
      OK)   nok=$((nok+1)) ;;
      WARN) warn "$name: $detail" ;;
      FAIL) bad "$name: $detail" ;;
    esac
  done <<< "$out"
  ok "$nok operators flagged fips-compliant=true"
}

# ------------------------------------------------------------ node probe ---
# One debug pod per node gathers what T-19, T-21 and T-23 read, so each node
# is visited once. Cached for the run; retried, as in T-01.
NODE_CACHE=""
NODE_PROBE='
udevadm settle 2>/dev/null
for d in $(lsblk -rpno NAME,FSTYPE | awk "\$2==\"crypto_LUKS\"{print \$1}"); do
  v=$(cryptsetup luksDump "$d" 2>/dev/null | awk "/^Version:/{print \$2; exit}")
  cl=$(clevis luks list -d "$d" 2>/dev/null)
  t=$(echo "$cl" | grep -c tang)
  tp=$(echo "$cl" | grep -c tpm2)
  echo "LUKS=$d v=$v tang=$t tpm=$tp"
  thr=$(echo "$cl" | sed -n "s/.*\"t\":\([0-9]*\).*/\1/p" | head -1)
  echo "TANGTHR=$d ${thr:-none}"
  for u in $(echo "$cl" | grep -o "http[s]*://[^\"]*"); do
    h=${u#*://}; h=${h%%/*}; h=${h%%:*}
    ip=$(getent hosts "$h" 2>/dev/null | awk "{print \$1; exit}")
    [ -z "$ip" ] && case "$h" in *[!0-9.]*) ;; *) ip="$h" ;; esac
    echo "TANGURL=$d $u ${ip:-unresolved}"
  done
done
lsblk -rpno NAME,TYPE,FSTYPE,LABEL | awk "(\$2==\"disk\"||\$2==\"part\") && \$3!=\"\" && \$3!=\"crypto_LUKS\" && \$4!=\"boot\" && \$4!=\"EFI-SYSTEM\" {print \"PLAIN=\"\$1\" \"\$3}"
echo "CHRONYD=$(systemctl is-active chronyd 2>/dev/null)"
echo "NTPSYNC=$(timedatectl show -p NTPSynchronized --value 2>/dev/null)"
echo "NOUSB=$(tr " " "\n" </proc/cmdline | grep -cx nousb)"
echo "USBGUARD=$(systemctl is-active usbguard 2>/dev/null)"
echo "VFIO_IOMMU_TYPE1=$([ -d /sys/module/vfio_iommu_type1 ] && echo 1 || echo 0)"
for p in /proc/[0-9]*; do
  lib=$(grep -o "/[^ ]*libcrypto[^ ]*" $p/maps 2>/dev/null | head -1)
  [ -z "$lib" ] && continue
  case "$lib" in */lib64/*) continue ;; esac
  uid=$(grep -o "pod[0-9a-f]\{8\}[0-9a-f_-]*" $p/cgroup 2>/dev/null | head -1 | sed "s/^pod//" | tr _ -)
  echo "NONRHELCRYPTO=${uid:-host} $lib $(cat $p/comm 2>/dev/null)"
done
# Network (T-36): the default route, and the storage bridge.
echo DEFROUTES=$(ip -4 route show default | wc -l)
echo DEFDEV=$(ip -4 route show default | sed -n "s/.* dev \([^ ]*\).*/\1/p" | sort -u | tr "\n" " ")
[ -d /sys/class/net/br-ex ] && echo BREX=1 || echo BREX=0
if [ -d /sys/class/net/br-storage ]; then
  echo BRS=1
  echo BRPORTS=$(ls /sys/class/net/br-storage/brif 2>/dev/null | tr "\n" " ")
  echo BRADDR=$(ip -4 -o addr show br-storage | wc -l)
  echo BRNEVER=$(nmcli -g ipv4.never-default connection show br-storage 2>/dev/null)
  echo BRNODNS=$(nmcli -g ipv4.ignore-auto-dns connection show br-storage 2>/dev/null)
else
  echo BRS=0
fi
echo END=1
'
# The reason a listing failed: the last error oc printed, on one line.
lerr() { tr '\n' ' ' < "$1/err" 2>/dev/null | cut -c1-160; }
# The reason the last node probe attempt failed.
node_probe_why() {
  local w; w=$(tr '\n' ' ' < "$NODE_CACHE/$1.err" 2>/dev/null | cut -c1-160)
  echo "${w:-no error from oc; the probe did not reach END}"
}
node_probe() {
  [ -z "$NODE_CACHE" ] && NODE_CACHE=$(mktemp -d)
  local f="$NODE_CACHE/$1" attempt
  if ! grep -q '^END=1' "$f" 2>/dev/null; then
    for attempt in 1 2 3; do
      oc debug "node/$1" -n default --quiet -- chroot /host /bin/bash -c "$NODE_PROBE" 2>"$f.err" | tr -d '\r' > "$f"
      grep -q '^END=1' "$f" && break
      [ "$attempt" -lt 3 ] && sleep 5
    done
  fi
  grep -q '^END=1' "$f" && cat "$f"
}
is_hosted() { [ "$(jp infrastructure cluster "" '{.status.controlPlaneTopology}')" = External ]; }

# A hosted cluster's control plane (API servers, etcd) and its ACS Central
# run on the hub: those checks read the hub, through HUB_KUBECONFIG, in the
# hosted control plane namespace clusters-<cluster>.
hub_oc() { [ -n "${HUB_KUBECONFIG:-}" ] || return 1; KUBECONFIG="$HUB_KUBECONFIG" oc "$@"; }

# --------------------------------------------------------------- T-19 ------
# Encryption at rest on local disks (3.13.16). Every filesystem a node holds
# is inside LUKS2 with a Tang binding, except /boot and the EFI partition,
# which RHCOS never encrypts. On compliant-dev-infra: root, etcd and the
# LVM Storage disks (MOC-issues #672, #811).
run_t19() {
  hdr "T-19  Local disks encrypted: LUKS2, unlocked by Tang or TPM2 (3.13.16)"
  # KubeVirt workers' disks are volumes on the hypervisor cluster, checked
  # there. Agent (bare-metal) workers have their own disks: test them.
  if is_hosted && [ "$(oc get infrastructure cluster -o jsonpath='{.status.platformStatus.type}' 2>/dev/null)" = KubeVirt ]; then
    skip "KubeVirt hosted cluster: its workers' disks are the hypervisor's"; return
  fi
  local n out luks bad_n
  for n in $(oc get nodes -o jsonpath='{.items[*].metadata.name}'); do
    out=$(node_probe "$n") || { bad "$n  could not run the node probe: $(node_probe_why "$n")"; continue; }
    luks=$(echo "$out" | grep -c '^LUKS=')
    bad_n=$(echo "$out" | grep '^LUKS=' | grep -v -E 'v=2 tang=[1-9]' | grep -v -E 'v=2 tang=0 tpm=[1-9]' | sed 's/^LUKS=//' | tr '\n' ' ')
    local plain; plain=$(echo "$out" | sed -n 's/^PLAIN=//p' | tr '\n' ' ')
    if [ "$luks" = 0 ]; then bad "$n  no LUKS devices"
    elif [ -n "$bad_n" ]; then bad "$n  not LUKS2 with Tang or TPM2: $bad_n"
    elif [ -n "$plain" ]; then bad "$n  unencrypted filesystem(s): $plain"
    else
      local how; how=$(echo "$out" | grep '^LUKS=' | awk '{t+=substr($3,6); p+=substr($4,5)} END{s=""; if(t>0)s="Tang"; if(p>0)s=s (s?" and ":"") "TPM2"; print s}')
      ok "$n  $luks LUKS2 device(s), all bound to $how; no unencrypted filesystems"
    fi

    # Redundancy, not just presence. `clevis luks list` prints one sss line
    # however many Tang urls it holds, so counting the word "tang" cannot
    # tell two servers from one name for one server. Resolve each url and
    # count distinct addresses.
    local urls nurl addrs naddr thr
    urls=$(echo "$out" | sed -n 's/^TANGURL=//p')
    nurl=$(echo "$urls" | awk '{print $2}' | sort -u | grep -c .)
    addrs=$(echo "$urls" | awk '{print $3}' | grep -v '^unresolved$' | sort -u)
    naddr=$(echo "$addrs" | grep -c .)
    thr=$(echo "$out" | sed -n 's/^TANGTHR=//p' | awk '{print $2}' | sort -u | tr '\n' ',' | sed 's/,$//')
    if [ "$nurl" -gt 0 ]; then
      if [ "$naddr" -lt 2 ]; then
        warn "$n  no Tang redundancy: $nurl distinct pin url(s) resolve to one address ($(echo $addrs)), sss threshold ${thr:-?} (MOC-issues #810)"
      else
        ok "$n  Tang pins resolve to $naddr distinct addresses ($(echo $addrs | tr '\n' ' ')), sss threshold ${thr:-?}"
      fi
    fi
  done
}

# --------------------------------------------------------------- T-20 ------
# Session limits (3.1.11, 3.13.9): OAuth tokens expire and time out when
# idle. On a hosted cluster they are set on the HostedCluster, on the hub.
# A hub checks its own OAuth and every HostedCluster's (the harness's H-05).
t20_tokens() { # t20_tokens <label> <age> <idle>
  [ -n "$2" ] && [ "$2" -gt 0 ] 2>/dev/null && [ "$2" -le 86400 ] && ok "$1: access tokens expire after ${2}s" \
    || bad "$1: accessTokenMaxAgeSeconds '${2:-unset}' (want <= 86400)"
  [ -n "$3" ] && ok "$1: idle timeout $3" || bad "$1: accessTokenInactivityTimeout unset"
}
run_t20() {
  hdr "T-20  OAuth token lifetime and idle timeout (3.1.11)"
  local tc='{.spec.configuration.oauth.tokenConfig.accessTokenMaxAgeSeconds} {.spec.configuration.oauth.tokenConfig.accessTokenInactivityTimeout}'
  if is_hosted; then
    [ -z "${HUB_KUBECONFIG:-}" ] && { skip "hosted cluster: set on its HostedCluster; set HUB_KUBECONFIG to check it"; return; }
    local age idle
    read -r age idle <<< "$(hub_oc get hostedcluster -A -o jsonpath="{range .items[?(@.metadata.name==\"$CLUSTER\")]}$tc{end}")"
    t20_tokens "HostedCluster $CLUSTER" "$age" "$idle"; return
  fi
  t20_tokens "this cluster" "$(jp oauth cluster "" '{.spec.tokenConfig.accessTokenMaxAgeSeconds}')" \
    "$(jp oauth cluster "" '{.spec.tokenConfig.accessTokenInactivityTimeout}')"
  oc get crd hostedclusters.hypershift.openshift.io >/dev/null 2>&1 || return
  local hc age idle
  while read -r hc age idle; do
    [ -n "$hc" ] && t20_tokens "HostedCluster $hc" "$age" "$idle"
  done <<< "$(oc get hostedcluster -A -o jsonpath="{range .items[*]}{.metadata.name} $tc{\"\\n\"}{end}" 2>/dev/null)"
}

# --------------------------------------------------------------- T-29 ------
# A hub's hosted clusters, read from the hub (the harness's H-01, H-06,
# H-07): each HostedCluster Available with an OAuth callback URL, each
# NodePool with the nodes it asks for. PARKED_NODEPOOLS, a regex on
# <cluster>/<nodepool>, names pools stopped on purpose (a GPU VM worker
# that should not hold its GPUs between runs): a NOTE, not a FAIL.
run_t29() {
  hdr "T-29  Hosted clusters and NodePools (from the hub)"
  if ! oc get crd hostedclusters.hypershift.openshift.io >/dev/null 2>&1; then skip "not a hub (no HostedCluster API)"; return; fi
  local hc av cb pool c want have n=0
  while read -r hc av cb; do
    [ -n "$hc" ] || continue; n=$((n+1))
    [ "$av" = True ] && ok "HostedCluster $hc Available" || bad "HostedCluster $hc Available=${av:-unknown}"
    [ -n "$cb" ] && ok "HostedCluster $hc has an OAuth callback URL" \
      || bad "HostedCluster $hc has no status.oauthCallbackURLTemplate: its SSO cannot log in"
  done <<< "$(oc get hostedcluster -A -o jsonpath='{range .items[*]}{.metadata.name} {.status.conditions[?(@.type=="Available")].status} {.status.oauthCallbackURLTemplate}{"\n"}{end}' 2>/dev/null)"
  [ "$n" = 0 ] && { skip "no HostedClusters"; return; }
  while read -r pool c want have; do
    [ -n "$pool" ] || continue
    if [ "${want:-1}" = "${have:-0}" ]; then ok "NodePool $c/$pool has ${have:-0} of ${want:-1} nodes"
    elif [ -n "${PARKED_NODEPOOLS:-}" ] && printf '%s\n' "$c/$pool" | grep -qE "$PARKED_NODEPOOLS"; then
      info "NOTE NodePool $c/$pool has ${have:-0} of ${want:-1} nodes, parked by PARKED_NODEPOOLS"
    else bad "NodePool $c/$pool has ${have:-0} of ${want:-1} nodes"; fi
  done <<< "$(oc get nodepool -A -o jsonpath='{range .items[*]}{.metadata.name} {.spec.clusterName} {.spec.replicas} {.status.replicas}{"\n"}{end}' 2>/dev/null)"
}

# --------------------------------------------------------------- T-30 ------
# Unrequested GPUs (the harness's C-09, oac-apps #208): the container toolkit
# refuses NVIDIA_VISIBLE_DEVICES from an unprivileged pod, and only the GPU
# Operator may use the nvidia* RuntimeClasses. Without the first, any pod
# that sets the variable and runs on the nvidia runtime gets every GPU.
run_t30() {
  hdr "T-30  Unrequested GPU protections"
  [ -z "$(oc get clusterpolicy -o name 2>/dev/null)" ] && { skip "no GPU Operator ClusterPolicy"; return; }
  local env act
  env=$(oc get clusterpolicy -o jsonpath='{.items[0].spec.toolkit.env[?(@.name=="ACCEPT_NVIDIA_VISIBLE_DEVICES_ENVVAR_WHEN_UNPRIVILEGED")].value}' 2>/dev/null)
  [ "$env" = false ] && ok "toolkit refuses unrequested NVIDIA_VISIBLE_DEVICES" \
    || bad "toolkit does not set ACCEPT_NVIDIA_VISIBLE_DEVICES_ENVVAR_WHEN_UNPRIVILEGED=false (got '${env:-unset}')"
  if ! oc get validatingadmissionpolicy nvidia-runtimeclass-operator-only >/dev/null 2>&1; then
    warn "admission policy nvidia-runtimeclass-operator-only is missing"; return
  fi
  act=$(jp validatingadmissionpolicybinding nvidia-runtimeclass-operator-only "" '{.spec.validationActions}')
  case "$act" in
    *Deny*) ok "nvidia* RuntimeClasses are restricted to the GPU Operator ($act)" ;;
    "")     warn "admission policy binding nvidia-runtimeclass-operator-only is missing" ;;
    *)      warn "admission policy nvidia-runtimeclass-operator-only is not enforcing ($act)" ;;
  esac
}

# --------------------------------------------------------------- T-21 ------
# Time sync (3.3.7): audit records are only comparable if clocks agree.
# timedatectl, not chronyc: a debug pod cannot reach chronyd's socket
# ("506 Cannot talk to daemon").
run_t21() {
  hdr "T-21  Clocks synchronised (3.3.7)"
  is_hosted && { skip "hosted cluster: no debug pods"; return; }
  local n out d sync
  for n in $(oc get nodes -o jsonpath='{.items[*].metadata.name}'); do
    out=$(node_probe "$n") || { bad "$n  could not run the node probe: $(node_probe_why "$n")"; continue; }
    d=$(echo "$out" | sed -n 's/^CHRONYD=//p'); sync=$(echo "$out" | sed -n 's/^NTPSYNC=//p')
    [ "$d" = active ] && [ "$sync" = yes ] && ok "$n  chronyd active, NTP synchronised" \
      || bad "$n  chronyd ${d:-unknown}, NTPSynchronized=${sync:-unknown}"
  done
}

# --------------------------------------------------------------- T-22 ------
# Audit logging (3.3.1, 3.3.2): the API servers log request bodies, and the
# logs leave the cluster for Loki. No scanner checks that Loki accepts them;
# on 2026-11-19 it refused about 110 pushes a minute until its audit tenant
# limits were raised.
run_t22() {
  hdr "T-22  API audit profile and forwarding (3.3.1)"
  local prof; prof=$(jp apiserver cluster "" '{.spec.audit.profile}')
  case "$prof" in
    WriteRequestBodies|AllRequestBodies) ok "API audit profile $prof" ;;
    *) bad "API audit profile '${prof:-Default}' (want WriteRequestBodies)" ;;
  esac
  if ! oc get ns openshift-logging >/dev/null 2>&1; then bad "no openshift-logging: audit logs are not forwarded"; return; fi
  local clf ready
  clf=$(oc get clusterlogforwarder -n openshift-logging -o jsonpath='{range .items[*]}{.metadata.name}:{.spec.pipelines[*].inputRefs}{"\n"}{end}' 2>/dev/null | grep '"audit"' | cut -d: -f1 | head -1)
  [ -z "$clf" ] && { bad "no ClusterLogForwarder with the audit input"; return; }
  ready=$(jp clusterlogforwarder "$clf" openshift-logging '{.status.conditions[?(@.type=="Ready")].status}')
  [ "$ready" = True ] && ok "ClusterLogForwarder $clf forwards audit, Ready" || bad "ClusterLogForwarder $clf Ready=$ready"
  # Ready says nothing about the collector pods: on 2026-12-06 all six on
  # the hub kept exiting (Vector BufferTooSmall, MOC-issues #880) while the
  # ClusterLogForwarder stayed Ready. Each exit is a window in which audit
  # events may not leave the node. A restart in the last hour WARNs; three
  # or more restarts on a pod with the latest in that hour FAILs.
  local rs
  rs=$(oc get pods -n openshift-logging -l "app.kubernetes.io/instance=$clf" -o json 2>/dev/null | python3 -c '
import json, sys, datetime
now = datetime.datetime.now(datetime.timezone.utc)
recent = []; pods = 0
for p in json.load(sys.stdin).get("items", []):
    pods += 1
    for c in (p.get("status") or {}).get("containerStatuses") or []:
        n = c.get("restartCount", 0)
        t = ((c.get("lastState") or {}).get("terminated") or {}).get("finishedAt")
        if n and t:
            ago = (now - datetime.datetime.fromisoformat(t.replace("Z", "+00:00"))).total_seconds()
            if ago < 3600:
                recent.append((n, p["metadata"]["name"]))
print(pods, len(recent), max([n for n, _ in recent] or [0]), " ".join(sorted(set(x for _, x in recent))))
' 2>/dev/null)
  set -- $rs
  if [ -z "$1" ] || [ "$1" = 0 ]; then info "no collector pods found for $clf: restarts not checked"
  elif [ "$2" = 0 ]; then ok "the $1 $clf collector pod(s) have not restarted in the last hour"
  elif [ "$3" -ge 3 ]; then bad "$2 of $1 $clf collector pod(s) restarted in the last hour, up to $3 restarts each ($4): audit events may not be forwarded"
  else warn "$2 of $1 $clf collector pod(s) restarted in the last hour ($4)"
  fi
  # Over the rate limit: the collector buffers and retries (WARN). Over the
  # line size limit: the line is dropped, an audit record lost (FAIL).
  local p logs rate=0 size=0 c
  for p in $(oc get pods -n openshift-logging -o name 2>/dev/null | grep loki-distributor); do
    logs=$(oc logs -n openshift-logging "$p" --since=10m 2>/dev/null | grep 'write operation failed')
    c=$(printf '%s\n' "$logs" | grep -c 'rate limit exceeded'); rate=$((rate+c))
    c=$(printf '%s\n' "$logs" | grep -c 'max entry size'); size=$((size+c))
  done
  if oc get lokistack -n openshift-logging -o name 2>/dev/null | grep -q .; then
    [ "$size" = 0 ] && ok "no audit lines dropped for size in the last 10 minutes" \
      || bad "$size audit line(s) over Loki's line size limit in the last 10 minutes: dropped"
    [ "$rate" = 0 ] && ok "Loki under its rate limit in the last 10 minutes" \
      || warn "Loki over its rate limit $rate time(s) in the last 10 minutes; the collector retries (a scan's results can burst)"
  else
    info "no LokiStack here: forwarded to a remote Loki, not checked"
  fi
}

# --------------------------------------------------------------- T-23 ------
# Removable media (3.8.7): stage C boots every node with `nousb`; USBGuard
# runs on the masters (99-master-usbguard-enable). Either one blocks USB
# storage; a node with neither FAILs.
run_t23() {
  hdr "T-23  USB storage blocked (3.8.7)"
  is_hosted && { skip "hosted cluster: no debug pods"; return; }
  local n out nousb guard
  for n in $(oc get nodes -o jsonpath='{.items[*].metadata.name}'); do
    out=$(node_probe "$n") || { bad "$n  could not run the node probe: $(node_probe_why "$n")"; continue; }
    nousb=$(echo "$out" | sed -n 's/^NOUSB=//p'); guard=$(echo "$out" | sed -n 's/^USBGUARD=//p')
    if [ "$nousb" = 1 ] || [ "$guard" = active ]; then ok "$n  nousb=$nousb usbguard=${guard:-absent}"
    else bad "$n  USB not blocked: no nousb, usbguard ${guard:-absent}"; fi
  done
}

# --------------------------------------------------------------- T-24 ------
# A compliant hub refuses non-compliant hosted clusters and cleartext
# FlashBlade storage (MOC-issues #752). Warn-only policies do not count.
run_t24() {
  hdr "T-24  Hub admission policies enforce (Deny)"
  if ! oc get crd hostedclusters.hypershift.openshift.io >/dev/null 2>&1; then skip "not a hub (no HostedCluster API)"; return; fi
  local b act
  for b in compliant-hosted-clusters flashblade-nfs-tls; do
    act=$(jp validatingadmissionpolicybinding "$b" "" '{.spec.validationActions}')
    case "$act" in
      *Deny*) ok "$b: $act" ;;
      "")     bad "$b: binding missing" ;;
      *)      bad "$b: $act (not enforcing)" ;;
    esac
  done
}

# A namespace is closed when every pod in it is isolated in both
# directions. A pod selected by any Ingress policy is denied all ingress
# except what that policy and its siblings allow, so an all-pods policy
# counts whether or not it carries rules: a zero-rule default-deny, the
# pair our guardrails render, and HyperShift's all-pods allow policies in
# a clusters-* namespace all close the direction they name. Namespaces in
# networkpolicy-default-deny-accepted.txt WARN (the recorded gap, see
# HUB-AND-CLUSTER-RUNBOOK 4.14); anything else FAILs. Found missing by the AI UAT
# Harness, not by this script (MOC-issues #832).
NP_DEFAULT_DENY_ACCEPTED="${NP_DEFAULT_DENY_ACCEPTED:-$VERIFY_DATA_DIR/networkpolicy-default-deny-accepted.txt}"
run_t25() {
  hdr "T-25  Namespaces have a default-deny NetworkPolicy (SC-7)"
  local d out
  d=$(mktemp -d)
  oc get networkpolicy -A -o json > "$d/np.json" 2>"$d/err" || { bad "could not list NetworkPolicies: $(lerr "$d")"; rm -rf "$d"; return; }
  oc get ns -o json > "$d/ns.json" 2>"$d/err" || { bad "could not list namespaces: $(lerr "$d")"; rm -rf "$d"; return; }
  out=$(python3 - "$d/ns.json" "$d/np.json" "$NP_DEFAULT_DENY_ACCEPTED" <<'EOF'
import json, re, sys
ns_items = json.load(open(sys.argv[1]))["items"]
np_items = json.load(open(sys.argv[2]))["items"]
accepted = {}
try:
    for line in open(sys.argv[3]):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        name, _, reason = line.partition(" ")
        accepted[name] = reason.strip()
except FileNotFoundError:
    pass

# Accumulate cover per namespace from policies that select every pod. A
# policy that names a direction isolates that direction for every pod it
# selects, and only what it allows gets through, so its rules do not
# change whether the direction is closed by default.
cover = {}
for p in np_items:
    spec = p.get("spec") or {}
    sel = spec.get("podSelector") or {}
    if sel.get("matchLabels") or sel.get("matchExpressions"):
        continue
    ns = p["metadata"]["namespace"]
    seen = cover.setdefault(ns, set())
    for t in spec.get("policyTypes") or []:
        if t in ("Ingress", "Egress"):
            seen.add(t)

for n in sorted(x["metadata"]["name"] for x in ns_items):
    # Anchor "default": re.match is not anchored at the end, so a bare
    # "default" alternative also skipped default-broker and anything else
    # merely starting with it. The scan rule this mirrors compares the name
    # exactly (jq .metadata.name != "default"), so T-25 was quieter than the
    # rule it is meant to check from the other side.
    if re.match(r"^(default$|kube-|openshift$|openshift-)", n):
        continue
    if (x := next(i for i in ns_items if i["metadata"]["name"] == n))["status"].get("phase") == "Terminating":
        continue
    have = cover.get(n, set())
    if {"Ingress", "Egress"} <= have:
        continue
    missing = ", ".join(sorted({"Ingress", "Egress"} - have)) or "both"
    if n in accepted:
        print("WARN\t%s: no default-deny (%s); accepted: %s" % (n, missing, accepted[n]))
    else:
        print("FAIL\t%s: no default-deny (missing %s)" % (n, missing))
EOF
) || { bad "could not evaluate NetworkPolicies"; rm -rf "$d"; return; }
  rm -rf "$d"
  local nfail=0
  while IFS=$'\t' read -r verdict msg; do
    [ -z "$verdict" ] && continue
    case "$verdict" in
      FAIL) bad "$msg"; nfail=$((nfail+1)) ;;
      WARN) warn "$msg" ;;
    esac
  done <<< "$out"
  [ "$nfail" -eq 0 ] && ok "every namespace outside openshift-*/kube-* is default-denied or accepted"
}

# --------------------------------------------------------------- T-26 ------
# An alert that fires and reaches nobody is not monitoring (AU-6). T-16's
# file-integrity rule and the etcd-backup staleness rule (MOC-issues #833)
# both depend on this, and its absence is why T-16's own message carries a
# parenthetical about it. Checks the platform Alertmanager's receivers, not
# whether a notification was actually delivered.
run_t26() {
  hdr "T-26  Alerts reach a destination (AU-6)"
  local raw out total live
  raw=$(oc get secret alertmanager-main -n openshift-monitoring -o jsonpath='{.data.alertmanager\.yaml}' 2>/dev/null | base64 -d 2>/dev/null)
  if [ -z "$raw" ]; then
    if jp configmap cluster-monitoring-config openshift-monitoring '{.data.config\.yaml}' | grep -qE 'alertmanagerMain:' ; then
      skip "no alertmanager-main secret; alertmanagerMain is configured in cluster-monitoring-config, check it by hand"
    else
      bad "no alertmanager-main secret in openshift-monitoring"
    fi
    return
  fi
  local f; f=$(mktemp); printf '%s' "$raw" > "$f"
  out=$(python3 - "$f" <<'EOF'
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]).read()) or {}
rs = d.get("receivers") or []
live = []
for r in rs:
    cfgs = [k for k in r if k != "name" and r.get(k)]
    if cfgs:
        live.append("%s(%s)" % (r.get("name", "?"), ",".join(sorted(cfgs))))
print("TOTAL\t%d" % len(rs))
print("LIVE\t%s" % " ".join(live))
EOF
) || { rm -f "$f"; bad "could not parse alertmanager.yaml"; return; }
  rm -f "$f"
  total=$(echo "$out" | awk -F'\t' '$1=="TOTAL"{print $2}')
  live=$(echo "$out" | awk -F'\t' '$1=="LIVE"{print $2}')
  if [ -z "$live" ]; then
    warn "$total receiver(s) defined, all empty: every alert fires and notifies nobody. A central alert destination is P9 (runbook 11)"
  else
    ok "alerts have somewhere to go: $live"
  fi
}

# --------------------------------------------------------------- T-27 ------
# A ServiceMonitor that collects nothing leaves its namespace looking
# monitored while no data arrives: MetalLB's two were refused on every
# cluster, production included, for an unknown period (MOC-issues #834).
#
# This asks the scrape, not the event. The first version read Kubernetes
# events with reason=InvalidConfiguration, which outlive the fault by their
# TTL and so lag it in both directions. It kept reporting four rejections
# that oac-apps#302 had already fixed, and - the half that matters - a
# monitor rejected longer ago than the TTL leaves no event at all, so a
# namespace whose monitoring has been dead for days is exactly the case the
# check could not see. On a fresh hub every rejection is recent and the check
# looks reliable; on an established one it quietly stops working
# (MOC-issues #836).
#
# Both stacks have to be read. A namespace outside openshift-* is scraped by
# user-workload Prometheus and not by the platform one, so reading only
# openshift-monitoring misreports it - the same trap as oac-apps#310. The
# targets API is read through the pod on localhost, which needs neither a
# route nor a token, so the old objection to checking this does not hold.
# state=active matters: the dropped-target list runs to tens of megabytes
# and comes back truncated through oc exec.
#
# Three states, which the event-based check collapsed into one:
#   scraped  at least one target up                      PASS
#   down     targets exist, none up                      FAIL, with lastError
#   absent   no target in either Prometheus               FAIL, with the
#            InvalidConfiguration event as explanation if one still exists
# Entries in monitoring-accepted.txt turn a FAIL into a WARN; an entry whose
# monitor is now scraped is reported so the line can come out.
#
# Two classes are skipped rather than listed as exceptions, because both are
# properties of the platform rather than gaps on any one cluster:
#
#   - Duplicate ServiceMonitors labelled
#     monitoring.openshift.io/collection-profile for a profile the cluster is
#     not running - six here for "minimal" while the cluster runs "full".
#     Inert by design, so they have no targets.
#   - ServiceMonitors in a namespace that holds no pods at all. On a hosted
#     cluster (controlPlaneTopology External) the cluster operators run on
#     the management cluster, so the guest carries eight empty
#     openshift-*-operator namespaces whose monitors can never select
#     anything. A monitor cannot collect from a namespace with nothing in
#     it, and saying so eight times teaches people to skim the output.
MONITORING_ACCEPTED="${MONITORING_ACCEPTED:-$VERIFY_DATA_DIR/monitoring-accepted.txt}"
run_t27() {
  hdr "T-27  ServiceMonitors are scraped (AU-2, SI-4)"
  local d out nfail=0 nsm nread=0 src ns pod ctr port
  d=$(mktemp -d)
  oc get servicemonitor -A -o json > "$d/sm.json" 2>"$d/err" \
    || { bad "could not list ServiceMonitors: $(lerr "$d")"; rm -rf "$d"; return; }
  nsm=$(python3 -c "import json;print(len(json.load(open('$d/sm.json'))['items']))")
  if [ "$nsm" = 0 ]; then skip "no ServiceMonitors on this cluster"; rm -rf "$d"; return; fi
  : > "$d/targets.json"
  for src in \
    "openshift-monitoring/prometheus-k8s-0/prometheus/9090" \
    "openshift-user-workload-monitoring/prometheus-user-workload-0/prometheus/9090"; do
    IFS=/ read -r ns pod ctr port <<< "$src"
    oc get pod "$pod" -n "$ns" >/dev/null 2>&1 || continue
    if oc exec "$pod" -n "$ns" -c "$ctr" -- \
         curl -s "http://localhost:$port/api/v1/targets?state=active" >> "$d/targets.json" 2>/dev/null; then
      printf '\n' >> "$d/targets.json"
      nread=$((nread+1))
    else
      warn "could not read targets from $ns/$pod"
    fi
  done
  if [ "$nread" = 0 ]; then
    warn "could not read targets from any Prometheus; cannot tell whether the $nsm ServiceMonitor(s) are scraped"
    rm -rf "$d"; return
  fi
  # Events are used only to explain a monitor that has no target. They never
  # decide the verdict, which is the whole point of #836.
  oc get events -A --field-selector reason=InvalidConfiguration -o json > "$d/ev.json" 2>/dev/null \
    || printf '{"items":[]}' > "$d/ev.json"
  # Namespaces that hold at least one pod. A ServiceMonitor in an empty
  # namespace has nothing to select; see the note above.
  oc get pods -A -o jsonpath='{range .items[*]}{.metadata.namespace}{"\n"}{end}' \
    2>/dev/null | sort -u > "$d/nswithpods.txt" || : > "$d/nswithpods.txt"
  local topology
  topology=$(oc get infrastructure cluster -o jsonpath='{.status.controlPlaneTopology}' 2>/dev/null)
  local profile
  profile=$(oc get cm cluster-monitoring-config -n openshift-monitoring \
    -o jsonpath='{.data.config\.yaml}' 2>/dev/null \
    | sed -n 's/^[[:space:]]*collectionProfile:[[:space:]]*//p' | head -1)
  [ -n "$profile" ] || profile=full
  out=$(python3 - "$d/sm.json" "$d/targets.json" "$d/ev.json" "$MONITORING_ACCEPTED" "$profile" "$d/nswithpods.txt" <<'EOF'
import json, sys

sms = json.load(open(sys.argv[1]))["items"]

# One JSON document per stack, one per line.
pools = {}
for line in open(sys.argv[2]):
    line = line.strip()
    if not line:
        continue
    try:
        doc = json.loads(line)
    except Exception:
        continue
    for t in doc.get("data", {}).get("activeTargets", []):
        parts = (t.get("scrapePool") or "").split("/")
        # serviceMonitor/<namespace>/<name>/<endpoint index>
        if len(parts) < 3 or parts[0] != "serviceMonitor":
            continue
        key = "%s/%s" % (parts[1], parts[2])
        s = pools.setdefault(key, {"n": 0, "up": 0, "err": ""})
        s["n"] += 1
        if t.get("health") == "up":
            s["up"] += 1
        elif not s["err"]:
            s["err"] = (t.get("lastError") or "").strip()

events = {}
for e in json.load(open(sys.argv[3])).get("items", []):
    o = e.get("involvedObject") or {}
    if o.get("kind") == "ServiceMonitor":
        events["%s/%s" % (o.get("namespace"), o.get("name"))] = (e.get("message") or "").strip()

accepted = {}
try:
    for line in open(sys.argv[4]):
        line = line.strip()
        if line and not line.startswith("#"):
            name, _, why = line.partition(" ")
            accepted[name] = why.strip()
except FileNotFoundError:
    pass

active_profile = sys.argv[5]
ns_with_pods = set(l.strip() for l in open(sys.argv[6]) if l.strip())

nup = 0
ninert = 0
nempty = 0
problems = {}
for sm in sms:
    m = sm["metadata"]
    key = "%s/%s" % (m["namespace"], m["name"])
    profile = (m.get("labels") or {}).get("monitoring.openshift.io/collection-profile")
    if profile and profile != active_profile:
        # A variant for a collection profile this cluster does not run.
        ninert += 1
        continue
    if ns_with_pods and m["namespace"] not in ns_with_pods:
        # Nothing runs there, so nothing can be scraped.
        nempty += 1
        continue
    s = pools.get(key)
    if s and s["up"]:
        nup += 1
        continue
    if s:
        problems[key] = "has %d target(s) and none up: %s" % (
            s["n"], (s["err"] or "no error reported")[:140])
    else:
        ev = events.get(key)
        if ev:
            problems[key] = "no target in either Prometheus; rejected: %s" % ev[:140]
        else:
            problems[key] = ("no target in either Prometheus, and no event says why "
                             "(rejected before the event expired, read by no "
                             "Prometheus, or its selector matches nothing)")

for key in sorted(problems):
    if key in accepted:
        print("WARN\t%s %s; accepted: %s" % (key, problems[key], accepted[key]))
    else:
        print("FAIL\t%s %s" % (key, problems[key]))

for key in sorted(accepted):
    if key not in problems and key in pools and pools[key]["up"]:
        print("STALE\t%s is listed in monitoring-accepted.txt and is being scraped on THIS cluster; "
              "check the others before removing the line" % key)

print("COUNT\t%d\t%d\t%d\t%d" % (nup, len(problems), ninert, nempty))
EOF
) || { bad "could not evaluate ServiceMonitor scrapes"; rm -rf "$d"; return; }
  rm -rf "$d"
  local nscraped nprob ninert nempty
  nscraped=$(echo "$out" | awk -F'\t' '$1=="COUNT"{print $2}')
  nprob=$(echo "$out" | awk -F'\t' '$1=="COUNT"{print $3}')
  ninert=$(echo "$out" | awk -F'\t' '$1=="COUNT"{print $4}')
  nempty=$(echo "$out" | awk -F'\t' '$1=="COUNT"{print $5}')
  [ -n "$ninert" ] || ninert=0
  [ -n "$nempty" ] || nempty=0
  while IFS=$'\t' read -r verdict msg; do
    case "$verdict" in
      FAIL)  bad "$msg"; nfail=$((nfail+1)) ;;
      WARN)  warn "$msg" ;;
      STALE) info "$msg" ;;
    esac
  done <<< "$(echo "$out" | grep -v '^COUNT')"
  [ "$ninert" -gt 0 ] && info "$ninert ServiceMonitor(s) skipped: variants for a collection profile other than '$profile'"
  [ "$nempty" -gt 0 ] && info "$nempty ServiceMonitor(s) skipped: their namespace holds no pods${topology:+ (controlPlaneTopology $topology)}"
  [ "$nfail" -eq 0 ] && ok "$nsm ServiceMonitor(s) in $nread Prometheus stack(s); $nscraped scraped, $nprob not, none unexplained"
}

# --------------------------------------------------------------- T-28 ------
# A PrometheusRule that no ruler loads is a silent no-op. The trap is that a
# rule in a user namespace is evaluated by Thanos Ruler, not by
# prometheus-user-workload, and only Thanos Ruler can see platform metrics
# such as kube_cronjob_* - so a rule placed where the wrong one evaluates it
# never fires and never errors. Checks every PrometheusRule is loaded
# somewhere and evaluating without error.
PROMETHEUSRULE_ACCEPTED="${PROMETHEUSRULE_ACCEPTED:-$VERIFY_DATA_DIR/prometheusrule-accepted.txt}"
run_t28() {
  hdr "T-28  PrometheusRules are loaded and evaluating (AU-6)"
  local d want got nrule
  d=$(mktemp -d)
  oc get prometheusrule -A -o json > "$d/pr.json" 2>"$d/err" \
    || { bad "could not list PrometheusRules: $(lerr "$d")"; rm -rf "$d"; return; }
  nrule=$(python3 -c "import json;print(len(json.load(open('$d/pr.json'))['items']))")
  if [ "$nrule" = 0 ]; then skip "no PrometheusRules on this cluster"; rm -rf "$d"; return; fi
  : > "$d/loaded"
  local src
  for src in \
    "openshift-monitoring/prometheus-k8s-0/prometheus/9090" \
    "openshift-user-workload-monitoring/prometheus-user-workload-0/prometheus/9090" \
    "openshift-user-workload-monitoring/thanos-ruler-user-workload-0/thanos-ruler/10902"; do
    local ns pod ctr port
    IFS=/ read -r ns pod ctr port <<< "$src"
    oc get pod "$pod" -n "$ns" >/dev/null 2>&1 || continue
    oc exec "$pod" -n "$ns" -c "$ctr" -- curl -s "http://localhost:$port/api/v1/rules" 2>/dev/null \
      | python3 -c "
import json, sys
try: d = json.load(sys.stdin)
except Exception: sys.exit(0)
for g in d.get('data', {}).get('groups', []):
    health = 'ok'
    for r in g.get('rules', []):
        if r.get('health') not in (None, 'ok'):
            health = r.get('health')
    print('%s\t%s\t%s' % (g.get('file', ''), g.get('name', ''), health))
" >> "$d/loaded" 2>/dev/null
  done
  if ! grep -q . "$d/loaded"; then
    warn "could not read loaded rules from any ruler; cannot tell whether the $nrule PrometheusRule(s) evaluate"
    rm -rf "$d"; return
  fi
  got=$(python3 - "$d/pr.json" "$d/loaded" "$PROMETHEUSRULE_ACCEPTED" <<'EOF'
import json, sys
items = json.load(open(sys.argv[1]))["items"]
accepted = {}
try:
    for line in open(sys.argv[3]):
        line = line.strip()
        if line and not line.startswith("#"):
            key, _, why = line.partition(" ")
            accepted[key] = why.strip()
except FileNotFoundError:
    pass
loaded = []
for line in open(sys.argv[2]):
    parts = line.rstrip("\n").split("\t")
    if len(parts) == 3:
        loaded.append(parts)
nbad = 0
for pr in items:
    ns = pr["metadata"]["namespace"]; name = pr["metadata"]["name"]
    # The operator writes one rule file per object, named
    # <namespace>-<name>-<uid>.yaml. Match on the uid: namespace and name can
    # both contain dashes, so the uid is the only unambiguous part.
    stem = "%s.yaml" % pr["metadata"]["uid"]
    hits = [l for l in loaded if l[0].endswith(stem)]
    key = "%s/%s" % (ns, name)
    if not hits:
        if key in accepted:
            print("WARN\t%s is loaded by no ruler; accepted: %s" % (key, accepted[key]))
        else:
            print("FAIL\t%s is loaded by no ruler: it never fires" % key); nbad += 1
    else:
        unhealthy = [l for l in hits if l[2] != "ok"]
        if unhealthy:
            print("FAIL\t%s/%s loaded but not healthy: %s" % (ns, name, ", ".join("%s=%s" % (l[1], l[2]) for l in unhealthy))); nbad += 1
print("NBAD\t%d" % nbad)
EOF
)
  rm -rf "$d"
  local nfail
  nfail=$(echo "$got" | awk -F'\t' '$1=="NBAD"{print $2}')
  while IFS=$'\t' read -r verdict msg; do
    case "$verdict" in
      FAIL) bad "$msg" ;;
      WARN) warn "$msg" ;;
    esac
  done <<< "$(echo "$got" | grep -v '^NBAD')"
  [ "${nfail:-1}" -eq 0 ] && ok "all $nrule PrometheusRule(s) loaded by a ruler and evaluating"
}

# --------------------------------------------------------------- T-31 ------
# Images from outside Red Hat's registries. T-18 starts from operators, so a
# plain chart's image (object-storage-proxy's HAProxy from Docker Hub was the
# one that showed the gap, 2026-12-11) never reached it. Every container image
# running on the cluster must come from a Red Hat registry, or have a line in
# image-fips-accepted.txt: "ok:" lines PASS, other lines WARN as recorded
# gaps, an image with no line FAILs.
IMAGE_FIPS_ACCEPTED="${IMAGE_FIPS_ACCEPTED:-$VERIFY_DATA_DIR/image-fips-accepted.txt}"
RH_IMAGE_PREFIXES="registry.redhat.io/ registry.access.redhat.com/ registry.connect.redhat.com/ quay.io/openshift-release-dev/ quay.io/openshift/"
run_t31() {
  hdr "T-31  Running images outside Red Hat's registries have a recorded FIPS decision"
  local d out
  d=$(mktemp -d)
  oc get pods -A -o json > "$d/pods.json" 2>"$d/err" || { bad "could not list pods: $(lerr "$d")"; rm -rf "$d"; return; }
  out=$(python3 - "$d/pods.json" "$IMAGE_FIPS_ACCEPTED" "$RH_IMAGE_PREFIXES" <<'EOF'
import json, re, sys
pods = json.load(open(sys.argv[1]))["items"]
rh = sys.argv[3].split()
def norm(i): return i.replace("/library/", "/", 1) if i.startswith("docker.io/library/") else i
def under(i, k): return i == k or i.startswith(k.rstrip("/") + "/")
acc = {}
try:
    for line in open(sys.argv[2]):
        line = line.strip()
        if line and not line.startswith("#"):
            k, _, why = line.partition(" ")
            acc[norm(k)] = why.strip()
except FileNotFoundError:
    pass
seen = {}
for p in pods:
    # Only pods that are or will be running: a finished Job's image is not
    # running, so it cannot fail the check.
    if p.get("status", {}).get("phase") in ("Succeeded", "Failed"):
        continue
    for c in p["spec"].get("containers", []) + p["spec"].get("initContainers", []):
        img = c["image"]
        if any(img.startswith(x) for x in rh):
            continue
        base = norm(re.sub(r"(@sha256:[0-9a-f]+|:[^/:@]+)$", "", img))
        seen.setdefault(base, set()).add(p["metadata"]["namespace"])
for base, nss in sorted(seen.items()):
    key = next((k for k in sorted(acc, key=len, reverse=True) if under(base, k)), None)
    where = ",".join(sorted(nss))[:60]
    if key is None:
        print("FAIL\t%s (%s): no recorded FIPS decision" % (base, where))
    elif acc[key].startswith("ok:"):
        print("OK\t%s" % base)
    else:
        print("WARN\t%s (%s): %s" % (base, where, acc[key][:110]))
EOF
)
  rm -rf "$d"
  local nok=0
  while IFS=$'\t' read -r lvl msg; do
    case "$lvl" in
      OK) nok=$((nok+1)) ;;
      WARN) warn "$msg" ;;
      FAIL) bad "$msg" ;;
    esac
  done <<< "$out"
  ok "$nok non-Red-Hat image(s) with an \"ok:\" decision"
}

# --------------------------------------------------------------- T-32 ------
# Registry exceptions. platform-hardening's allowedRegistries lets pods pull
# from anywhere on the list. Each registry outside Red Hat's needs a line in
# image-fips-accepted.txt, so an exception cannot be added without a FIPS
# decision, and a registry no running image uses is reported as stale.
run_t32() {
  hdr "T-32  Registry exceptions each have a recorded FIPS decision"
  local d out
  d=$(mktemp -d)
  oc get image.config.openshift.io cluster -o json > "$d/img.json" 2>/dev/null || { bad "could not read image.config"; rm -rf "$d"; return; }
  oc get pods -A -o json > "$d/pods.json" 2>"$d/err" || { bad "could not list pods: $(lerr "$d")"; rm -rf "$d"; return; }
  out=$(python3 - "$d/img.json" "$d/pods.json" "$IMAGE_FIPS_ACCEPTED" <<'EOF'
import json, sys
img = json.load(open(sys.argv[1]))
pods = json.load(open(sys.argv[2]))["items"]
def norm(i): return i.replace("/library/", "/", 1) if i.startswith("docker.io/library/") else i
def under(i, k): return i == k or i.startswith(k.rstrip("/") + "/")
RH = ("registry.redhat.io", "registry.access.redhat.com", "registry.connect.redhat.com", "quay.io/openshift-release-dev", "quay.io/openshift")
acc = {}
try:
    for line in open(sys.argv[3]):
        line = line.strip()
        if line and not line.startswith("#"):
            k, _, why = line.partition(" ")
            acc[norm(k)] = why.strip()
except FileNotFoundError:
    pass
allowed = (img.get("spec", {}).get("registrySources") or {}).get("allowedRegistries")
if not allowed:
    print("SKIP\tno allowedRegistries list: any registry may be pulled from")
    sys.exit(0)
used = set()
for p in pods:
    if p.get("status", {}).get("phase") in ("Succeeded", "Failed"):
        continue
    for c in p["spec"].get("containers", []) + p["spec"].get("initContainers", []):
        used.add(norm(c["image"]))
for reg in allowed:
    r = norm(reg)
    if r in RH:
        continue
    key = next((k for k in sorted(acc, key=len, reverse=True) if under(r, k)), None)
    if key is None:
        print("FAIL\t%s is allowed but has no recorded FIPS decision" % r)
    elif not any(under(u, r) for u in used):
        print("WARN\t%s is allowed but no running pod uses it (%s)" % (r, acc[key][:90]))
    else:
        print("OK\t%s" % r)
EOF
)
  rm -rf "$d"
  local nok=0
  while IFS=$'\t' read -r lvl msg; do
    case "$lvl" in
      OK) nok=$((nok+1)) ;;
      WARN) warn "$msg" ;;
      FAIL) bad "$msg" ;;
      SKIP) skip "$msg"; return ;;
    esac
  done <<< "$out"
  ok "$nok registry exception(s) in use with a recorded decision"
}

# --------------------------------------------------------------- T-33 ------
# What is actually loaded. A container image's OpenSSL does not follow the
# node's FIPS mode: Alpine's does not, RHEL's does. The node probe lists every
# process whose libcrypto is not in a lib64 directory (RHEL's location, also under
# /rootfs for the machine-config-daemon), which is
# how object-storage-proxy's Alpine HAProxy showed up (it loads OpenSSL's
# default provider only). Pods whose image has a line in image-fips-accepted.txt
# WARN; any other FAILs. Host processes are skipped. Go and Java processes do
# not use libcrypto and are not seen here.
run_t33() {
  hdr "T-33  No process runs a non-RHEL OpenSSL"
  local d n out
  d=$(mktemp -d)
  oc get pods -A -o json > "$d/pods.json" 2>"$d/err" || { bad "could not list pods: $(lerr "$d")"; rm -rf "$d"; return; }
  : > "$d/probe.txt"
  for n in $(oc get nodes -o jsonpath='{.items[*].metadata.name}'); do
    out=$(node_probe "$n") || { warn "$n  could not run the node probe: $(node_probe_why "$n")"; continue; }
    echo "$out" | sed -n "s/^NONRHELCRYPTO=/$n /p" >> "$d/probe.txt"
  done
  out=$(python3 - "$d/pods.json" "$d/probe.txt" "$IMAGE_FIPS_ACCEPTED" <<'EOF'
import json, re, sys
pods = json.load(open(sys.argv[1]))["items"]
byuid = {p["metadata"]["uid"]: p for p in pods}
for p in pods:
    h = p["metadata"].get("annotations", {}).get("kubernetes.io/config.hash")
    if h: byuid[h] = p
def norm(i): return i.replace("/library/", "/", 1) if i.startswith("docker.io/library/") else i
def under(i, k): return i == k or i.startswith(k.rstrip("/") + "/")
acc = {}
try:
    for line in open(sys.argv[3]):
        line = line.strip()
        if line and not line.startswith("#"):
            k, _, why = line.partition(" ")
            acc[norm(k)] = why.strip()
except FileNotFoundError:
    pass
found = {}
for line in open(sys.argv[2]):
    parts = line.split()
    if len(parts) < 4: continue
    node, uid, lib, comm = parts[0], parts[1], parts[2], " ".join(parts[3:])
    if uid == "host": continue
    p = byuid.get(uid)
    if p:
        nm = re.sub(r"-[a-z0-9]{5}$", "", re.sub(r"-[a-f0-9]{8,10}-[a-z0-9]{5}$", "", p["metadata"]["name"]))
        who = "%s/%s" % (p["metadata"]["namespace"], nm)
    else:
        who = "unknown pod " + uid[:8]
    imgs = sorted({norm(c["image"]) for c in p["spec"]["containers"] + p["spec"].get("initContainers", [])}) if p else []
    found.setdefault((who, comm, lib), set()).update(imgs)
for (who, comm, lib), imgs in sorted(found.items()):
    key = next((k for img in imgs for k in sorted(acc, key=len, reverse=True) if under(img, k)), None)
    msg = "%s: %s loads %s, not RHEL's OpenSSL" % (who, comm, lib)
    if key and not acc[key].startswith("ok:"):
        print("WARN\t%s; recorded: %s" % (msg, acc[key][:90]))
    else:
        print("FAIL\t" + msg)
EOF
)
  rm -rf "$d"
  local any=0
  while IFS=$'\t' read -r lvl msg; do
    case "$lvl" in
      WARN) warn "$msg"; any=1 ;;
      FAIL) bad "$msg"; any=1 ;;
    esac
  done <<< "$out"
  [ "$any" = 0 ] && ok "no pod process has a libcrypto from outside a lib64 directory"
}

# --------------------------------------------------------------- T-34 ------
# RHSB-2026-022 / KB 7151037. Under OLMv0 the ACS operator's SecuredCluster and
# Central roles aggregate into edit and admin, so anyone with edit in a
# namespace (the OpenShift Pipelines pipeline account included) can create a
# SecuredCluster, and the operator then binds its sensor account to
# cluster-wide roles. oac-apps' rhacs chart ships a ValidatingAdmissionPolicy
# that admits those writes only from a caller who can already list Secrets and
# update Deployments cluster-wide. Missing is FAIL; a binding that only audits
# or warns is WARN (the staged state before Deny).
run_t34() {
  hdr "T-34  Only cluster-privileged callers can write SecuredCluster and Central"
  local pol=rhacs-require-cluster-privileges acts
  if ! oc get crd securedclusters.platform.stackrox.io >/dev/null 2>&1; then
    skip "the ACS operator's SecuredCluster CRD is not installed"; return
  fi
  if ! oc get validatingadmissionpolicy "$pol" >/dev/null 2>&1; then
    bad "ValidatingAdmissionPolicy $pol is missing: a namespace edit or admin holder can create a SecuredCluster (RHSB-2026-022)"
    return
  fi
  acts=$(jp validatingadmissionpolicybinding "$pol" "" '{.spec.validationActions[*]}')
  if [ -z "$acts" ]; then
    bad "ValidatingAdmissionPolicyBinding $pol is missing: the policy is not enforced or audited"
  elif [[ " $acts " == *" Deny "* ]]; then
    ok "$pol denies writes from callers without cluster-wide Secrets list and Deployments update ($acts)"
  else
    warn "$pol does not deny ($acts): writes are only recorded"
  fi
}

# --------------------------------------------------------------- T-35 ------
# The ACS operator marks a SecuredCluster or Central it finds unsafe tainted
# (Tainted=True, reason UnsafeRBAC) and refuses to reconcile it, so nothing is
# deployed and the cluster never registers. It checks only a new resource, so
# this is what a fresh registration looks like after RHSB-2026-022 when the
# default edit or admin ClusterRole can create a SecuredCluster. HUB-AND-CLUSTER-RUNBOOK
# 4.11a has the recovery.
run_t35() {
  hdr "T-35  No SecuredCluster or Central is tainted"
  local out line any=0
  if ! oc get crd securedclusters.platform.stackrox.io >/dev/null 2>&1; then
    skip "the ACS operator's SecuredCluster CRD is not installed"; return
  fi
  out=$(oc get securedclusters,centrals -A -o jsonpath='{range .items[*]}{.kind}{" "}{.metadata.namespace}{"/"}{.metadata.name}{" "}{.status.conditions[?(@.type=="Tainted")].status}{"\n"}{end}' 2>/dev/null) \
    || { bad "could not list securedclusters and centrals"; return; }
  while read -r line; do
    [ -z "$line" ] && continue
    case "$line" in *" True") any=1; bad "${line% True} is tainted: the default edit or admin ClusterRole can create a SecuredCluster (HUB-AND-CLUSTER-RUNBOOK 4.11a)";; esac
  done <<< "$out"
  [ "$any" = 0 ] && ok "no SecuredCluster or Central is tainted"
}

# --------------------------------------------------------------- T-36 ------
# Node network, the part that fails silently (runbook 6.3, 13.6). Two
# defaults after a reboot put br-ex on the wrong NIC; an empty br-storage
# is "up" and reaches nothing. Evaluated from the node probe, so it costs
# no extra oc debug. The bridge is required only on a node that has a
# br-storage NodeNetworkConfigurationPolicy: other nodes (a hub's masters)
# can carry an empty one left by a pod, which is not a fault. A raw
# nameserver count is not checked: it is 1 to 3 on healthy nodes. What
# matters is that the storage port adds none (ignore-auto-dns).
t36_eval() { # t36_eval <node> <bridge expected 0|1> <probe output>
  local n="$1" want="$2" out="$3" routes dev brex
  routes=$(echo "$out" | sed -n 's/^DEFROUTES=//p')
  dev=$(echo "$out" | sed -n 's/^DEFDEV=//p' | sed 's/ *$//')
  brex=$(echo "$out" | sed -n 's/^BREX=//p')
  if [ "$routes" != 1 ]; then
    bad "$n  $routes default routes (${dev:-none}), want exactly one: the storage port is probably handing out a gateway"
  elif [ "$brex" = 1 ] && [ "$dev" != br-ex ]; then
    bad "$n  the default route is via $dev, not br-ex"
  else
    ok "$n  one default route, via $dev"
  fi
  local brs ports addr never nodns phys
  brs=$(echo "$out" | sed -n 's/^BRS=//p')
  if [ "$want" = 1 ] && [ "$brs" != 1 ]; then
    bad "$n  has a br-storage policy but no br-storage bridge"; return
  fi
  [ "$brs" = 1 ] || return
  if [ "$want" != 1 ]; then
    info "$n  br-storage exists with no policy for this node; not checked"; return
  fi
  ports=$(echo "$out" | sed -n 's/^BRPORTS=//p')
  addr=$(echo "$out" | sed -n 's/^BRADDR=//p')
  never=$(echo "$out" | sed -n 's/^BRNEVER=//p')
  nodns=$(echo "$out" | sed -n 's/^BRNODNS=//p')
  phys=$(echo "$ports" | tr ' ' '\n' | grep -v -e '^veth' -e '^$' | tr '\n' ' ')
  if [ -z "$phys" ]; then bad "$n  br-storage has no uplink (ports: ${ports:-none}); an empty bridge is up and reaches nothing (13.1)"
  elif [ "${addr:-0}" -lt 1 ]; then bad "$n  br-storage has uplink ${phys}but no IPv4 address"
  elif [ "$never" != yes ] || [ "$nodns" != yes ]; then
    bad "$n  br-storage ipv4.never-default='${never:-?}' ignore-auto-dns='${nodns:-?}', want yes and yes (6.3: the policy's auto-gateway and auto-dns false)"
  else ok "$n  br-storage: uplink ${phys}, address, never-default, ignore-auto-dns"; fi
}

run_t36() {
  hdr "T-36  Node network: one default route, a working storage bridge (runbook 6.3, 13.6)"
  if is_hosted && [ "$(oc get infrastructure cluster -o jsonpath='{.status.platformStatus.type}' 2>/dev/null)" = KubeVirt ]; then
    skip "KubeVirt hosted cluster: its workers are VMs on the hypervisor"; return
  fi
  local n out want nncp_hosts=""
  nncp_hosts=$(oc get nncp -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.nodeSelector.kubernetes\.io/hostname}{"\n"}{end}' 2>/dev/null | awk '$1 ~ /^br-storage/ {print $2}')
  [ -z "$nncp_hosts" ] && info "no br-storage NodeNetworkConfigurationPolicy: only the default route is checked"
  for n in $(oc get nodes -o jsonpath='{.items[*].metadata.name}'); do
    out=$(node_probe "$n") || { bad "$n  could not run the node probe: $(node_probe_why "$n")"; continue; }
    want=0; echo "$nncp_hosts" | grep -qx "$n" && want=1
    t36_eval "$n" "$want" "$out"
  done
}

# --------------------------------------------------------------- T-37 ------
# A Loki AlertingRule that the ruler never renders is a silent no-op, the
# same trap as T-28 for PrometheusRules, and T-28 does not look at Loki.
# The operator turns every AlertingRule the ruler selects into a key of the
# LokiStack's rules ConfigMap (logging-loki-rules-*); an alert that is not
# in one of them never fires. The hub's audit rules are the detection for
# reads of the hosted clusters' admin credentials (MOC-issues #947), which
# cannot be revoked, so they are checked by name here.
LOKI_ALERTS_REQUIRED="${LOKI_ALERTS_REQUIRED:-EtcdBackupJobFailed HostedClusterSecretsRead BreakGlassCertificateRequested BreakGlassCertificatesRevoked}"
run_t37() {
  hdr "T-37  Loki alerting rules are rendered by the ruler (AU-6)"
  if ! oc get crd alertingrules.loki.grafana.com >/dev/null 2>&1; then
    skip "no Loki operator here: no AlertingRule API"; return
  fi
  local d out
  d=$(mktemp -d)
  oc get alertingrule -A -o json > "$d/ar.json" 2>"$d/err" || { bad "could not list AlertingRules: $(lerr "$d")"; rm -rf "$d"; return; }
  oc get cm -n openshift-logging -o json > "$d/cm.json" 2>"$d/err" || { bad "could not list ConfigMaps in openshift-logging: $(lerr "$d")"; rm -rf "$d"; return; }
  out=$(python3 - "$d/ar.json" "$d/cm.json" "$LOKI_ALERTS_REQUIRED" <<'PYEOF'
import json, sys
rules = json.load(open(sys.argv[1]))["items"]
cms = [c for c in json.load(open(sys.argv[2]))["items"] if "-rules-" in c["metadata"]["name"]]
required = sys.argv[3].split()
rendered = "\n".join("\n".join((c.get("data") or {}).values()) for c in cms)
declared = set()
for r in rules:
    for g in r["spec"].get("groups", []):
        for x in g.get("rules", []):
            if x.get("alert"):
                declared.add(x["alert"])
if not rules:
    print("INFO\tno AlertingRules on this cluster")
    sys.exit(0)
nbad = 0
for a in sorted(declared):
    if ("alert: " + a) not in rendered:
        print("FAIL\tAlertingRule alert %s is declared but not in the ruler's rules ConfigMap: it never fires" % a)
        nbad += 1
for a in required:
    if a not in declared:
        print("FAIL\trequired alert %s has no AlertingRule" % a)
        nbad += 1
print("COUNT\t%d\t%d" % (len(declared), nbad))
PYEOF
)
  rm -rf "$d"
  local n=0 nb=0 lvl a b
  while IFS=$'\t' read -r lvl a b; do
    case "$lvl" in
      INFO) info "$a" ;;
      FAIL) bad "$a" ;;
      COUNT) n=$a; nb=$b ;;
    esac
  done <<< "$out"
  [ "$nb" = 0 ] && [ "$n" -gt 0 ] && ok "all $n Loki alert(s) rendered by the ruler"
}

run_t38() {
  hdr "T-38  Hosted-cluster admin alert knows this hub's pod network (AU-6)"
  if ! oc get crd alertingrules.loki.grafana.com >/dev/null 2>&1; then
    skip "no Loki operator here: no AlertingRule API"; return
  fi
  local d out
  d=$(mktemp -d)
  oc get alertingrule -A -o json > "$d/ar.json" 2>"$d/err" || { bad "could not list AlertingRules: $(lerr "$d")"; rm -rf "$d"; return; }
  oc get network.config cluster -o json > "$d/net.json" 2>/dev/null || { bad "could not read network.config"; rm -rf "$d"; return; }
  out=$(python3 - "$d/ar.json" "$d/net.json" <<'PYEOF'
import ipaddress, json, re, sys
rules = [r for r in json.load(open(sys.argv[1]))["items"]
         if r["metadata"]["name"].endswith("-admin-use")
         and r["metadata"]["namespace"].startswith("clusters-")]
nets = [ipaddress.ip_network(n["cidr"]) for n in
        json.load(open(sys.argv[2]))["spec"].get("clusterNetwork", [])]
if not rules:
    print("INFO\tno hosted-cluster admin-use rules here")
    sys.exit(0)
bad = 0
# A human reaches the API server from the VPN, never from the pod network.
outside = ["100.64.0.1"]
for r in rules:
    name = r["metadata"]["namespace"] + "/" + r["metadata"]["name"]
    expr = ""
    for g in r["spec"].get("groups", []):
        for x in g.get("rules", []):
            if x.get("alert") == "HostedClusterAdminFromOutside":
                expr = x.get("expr", "")
    bq = chr(96)  # no backtick literal here: bash 3.2 misparses one inside $( )
    m = re.search("ip !~ " + bq + "([^" + bq + "]*)" + bq, expr)
    if not m:
        print("FAIL\t%s: no source-address exclusion found in HostedClusterAdminFromOutside" % name)
        bad += 1
        continue
    rx = re.compile(m.group(1))
    for net in nets:
        if net.version != 4:
            continue
        probes = [net.network_address + 1, net.network_address + net.num_addresses // 2, net.broadcast_address - 1]
        miss = [str(p) for p in probes if not rx.fullmatch(str(p))]
        if miss:
            print("FAIL\t%s: pod network %s is not covered by the internal sources (%s not matched): "
                  "every component request would alert" % (name, net, ", ".join(miss)))
            bad += 1
    for ip in outside:
        if rx.fullmatch(ip):
            print("FAIL\t%s: internal sources match %s, a VPN address: the alert would not fire for a person" % (name, ip))
            bad += 1
print("COUNT\t%d\t%d" % (len(rules), bad))
PYEOF
)
  rm -rf "$d"
  local n=0 nb=0 lvl a b
  while IFS=$'\t' read -r lvl a b; do
    case "$lvl" in
      INFO) info "$a" ;;
      FAIL) bad "$a" ;;
      COUNT) n=$a; nb=$b ;;
    esac
  done <<< "$out"
  [ "$nb" = 0 ] && [ "$n" -gt 0 ] && ok "$n hosted-cluster admin-use rule(s) match the pod network and not VPN addresses"
}

# ---------------------------------------------------------------- main -----
command -v oc >/dev/null || { echo "oc not found" >&2; exit 2; }
oc whoami >/dev/null 2>&1 || { echo "not logged in (set KUBECONFIG)" >&2; exit 2; }

# api.<cluster>.<domain>:6443 -> <cluster>; a hosted cluster's kubeconfig
# may name api-internal-<cluster>.<hcp domain> instead.
CLUSTER=$(oc whoami --show-server | sed -E 's#^https://api(\.|-internal-)([^.]+)\..*#\2#')
HCP_NS="clusters-$CLUSTER"
# compliant-dev-workload0 is a GPU hypervisor: andalusia's worker VM holds
# its node's GPUs by design (runbook 4.8). Elsewhere nothing is allowed.
if [ -z "${GPU_CLAIM_ALLOW_NS+x}" ] && [ "$CLUSTER" = compliant-dev-workload0 ]; then
  GPU_CLAIM_ALLOW_NS='^clusters-andalusia$'
fi
if [ -z "${BASELINE_FILE:-}" ]; then
  if [ "$CLUSTER" = jetty ]; then BASELINE_FILE="$VERIFY_DATA_DIR/baseline-fail-counts.txt"
  else BASELINE_FILE="$VERIFY_DATA_DIR/baseline-$CLUSTER.txt"; fi
fi

printf '%sverification%s  —  %s  —  %s\n' "$B" "$N" "$(oc whoami --show-server)" "$(date -u '+%Y-%m-%d %H:%M UTC')"

ALL="t01 t02 t03 t04 t05 t06 t07 t10 t11 t12 t13 t14 t15 t16 t17 t18 t19 t20 t21 t22 t23 t24 t25 t26 t27 t28 t29 t30 t31 t32 t33 t34 t35 t36 t37 t38"
# No GPUs and no GPU Operator: the GPU tests have nothing to check.
HAS_GPU=0
{ oc get ns "$GPU_NS" >/dev/null 2>&1 || [ -n "$(oc get nodes -l nvidia.com/gpu.present=true -o name 2>/dev/null)" ]; } && HAS_GPU=1
RUN="${ONLY:-$ALL}"
for t in ${RUN//,/ }; do
  case "$t" in t06|t07|t12|t17|t30)
    if [ "$HAS_GPU" = 0 ]; then
      [ -z "$ONLY" ] && { hdr "$(echo "$t" | tr t T)  (GPU)"; skip "no GPU nodes or GPU Operator on this cluster"; }
      continue
    fi ;;
  esac
  if declare -f "run_$t" >/dev/null; then "run_$t"; else echo "no such test: $t" >&2; fi
done
[ -n "${NODE_CACHE:-}" ] && rm -rf "$NODE_CACHE"

printf '\n%s--------------------------------------------------%s\n' "$B" "$N"
printf '%sPASS %d%s   %sFAIL %d%s   %sWARN %d%s   SKIP %d\n' "$G" "$PASS" "$N" "$R" "$FAIL" "$N" "$Y" "$WARN" "$N" "$SKIP"
printf 'Not covered here: GPU switch turnaround (./gpu-switch-timing.sh, mutating),\n'
printf 'VM function (vms/test-vm*.sh), GPU-to-VM end-to-end (vms/gpu/test-gpu-vm.sh)\n'
[ "$FAIL" -gt 0 ] && exit 1 || exit 0
