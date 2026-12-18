#!/usr/bin/env bash
# Re-initialise AIDE on a hub or cluster's nodes, one at a time (runbook 4.10).
#
#   KUBECONFIG=... compliance/tools/aide-reinit.sh                  # plan: nodes AIDE reports Failed
#   KUBECONFIG=... compliance/tools/aide-reinit.sh --apply          # do it
#   KUBECONFIG=... compliance/tools/aide-reinit.sh --all --apply    # every node (after a node was added or removed)
#   KUBECONFIG=... compliance/tools/aide-reinit.sh --apply node-a node-b
#
# Re-initialising makes AIDE accept whatever is on the node now as the new
# baseline. Run it only after you have looked at what changed and it is
# expected (the runbook's AIDE rows list the expected writes). So it plans by
# default, and refuses while a MachineConfigPool is updating, because the
# baseline would then record a half-rolled node.
#
# The operator takes one re-init annotation at a time: setting it again before
# the operator has acted replaces the earlier one.
#
# What changed is listed for each node from its Failed result. Paths the
# runbook's AIDE rows call expected are counted; any other path is marked
# UNEXPECTED and --apply refuses until you look at it and pass
# --accept-unexpected. So each node is annotated,
# the script waits for the operator to clear the annotation, then for that
# node's status to go Succeeded with a newer probe time, and only then moves on.
set -uo pipefail

NS=openshift-file-integrity
FI=all-nodes
TIMEOUT=1800       # seconds to wait per node: the new result arrives on the next scan, ~15 min
APPLY=0; ALL=0; ACCEPT=0; NODES=()

while [ $# -gt 0 ]; do
  case "$1" in
    --apply) APPLY=1 ;;
    --all) ALL=1 ;;
    --accept-unexpected) ACCEPT=1 ;;
    --timeout) shift; TIMEOUT="$1" ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) NODES+=("$1") ;;
  esac
  shift
done

command -v oc >/dev/null && command -v jq >/dev/null || { echo "needs oc and jq" >&2; exit 2; }
oc whoami >/dev/null 2>&1 || { echo "not logged in (KUBECONFIG=${KUBECONFIG:-unset})" >&2; exit 2; }

phase=$(oc get fileintegrity "$FI" -n "$NS" -o jsonpath='{.status.phase}' 2>/dev/null)
[ "$phase" = Active ] || { echo "fileintegrity/$FI is '${phase:-missing}', not Active: nothing to do" >&2; exit 1; }

# Refuse while any pool is rolling or degraded. A hosted cluster has no
# MachineConfigPools (its NodePool rolls from the hub), so there is nothing to
# check from inside it: look at the NodePool on the hub first.
if grep -q '^machineconfigpools' <<<"$(oc api-resources --api-group=machineconfiguration.openshift.io -o name 2>/dev/null)"; then
  bad=$(oc get mcp -o json | jq -r '.items[] | select(
          ([.status.conditions[] | select(.type=="Updated").status][0] != "True") or
          ([.status.conditions[] | select(.type=="Updating").status][0] == "True") or
          ([.status.conditions[] | select(.type=="Degraded").status][0] == "True")) | .metadata.name')
  if [ -n "$bad" ]; then
    echo "refusing: MachineConfigPool(s) not settled: $(echo $bad)" >&2
    echo "re-initialising now would record a half-rolled node as the baseline" >&2
    exit 1
  fi
else
  echo "note: no MachineConfigPools here (hosted cluster); check the NodePool on the hub is not rolling" >&2
fi

status_json=$(oc get fileintegritynodestatuses -n "$NS" -o json)
if [ ${#NODES[@]} -eq 0 ]; then
  if [ $ALL -eq 1 ]; then
    filter='.'
  else
    filter='select(.lastResult.condition != "Succeeded")'
  fi
  while IFS= read -r n; do [ -n "$n" ] && NODES+=("$n"); done < <(
    echo "$status_json" | jq -r ".items[] | $filter | .nodeName" | sort)
fi
if [ ${#NODES[@]} -eq 0 ]; then
  echo "no node needs re-initialising (every node's last result is Succeeded; use --all to force)"
  exit 0
fi

echo "AIDE status now:"
echo "$status_json" | jq -r '.items[] | "  \(.nodeName)\t\(.lastResult.condition)\t\(.lastResult.lastProbeTime)"' | sort | column -t -s$'\t'
echo
# What AIDE saw, from each node's current Failed result (a node that is Succeeded now has nothing to show).
EXPECTED='^/hostroot/(etc/machine-config-daemon(-desired-config)?(/|$)|etc/mcd-currentconfig\.json|etc/hosts$|etc/containers/(policy\.json|registries\.conf)|etc/crio/crio\.conf\.d/|etc/keepalived/keepalived\.conf|etc/coredns/Corefile|etc/lvm/(archive|backup)/|var/lib/lvm|etc/kubernetes/node-feature-discovery|etc/securetty$|etc/systemd/system/chrony-wait\.service$)'
UNEXPECTED=0
for n in "${NODES[@]}"; do
  cm=$(echo "$status_json" | jq -r --arg n "$n" '[.items[] | select(.nodeName==$n and .lastResult.condition=="Failed") | .results[]? | select(.condition=="Failed")][-1].resultConfigMapName // ""')
  [ -z "$cm" ] && continue
  paths=$(oc get cm "$cm" -n "$NS" -o json 2>/dev/null | jq -r '.data.integritylog // ""' \
          | grep -oE ': /hostroot/.*$' | sed 's/^: //' | sort -u)
  [ -z "$paths" ] && continue
  total=$(echo "$paths" | wc -l | tr -d ' ')
  odd=$(echo "$paths" | grep -Ev "$EXPECTED" || true)
  nexp=$(echo "$paths" | grep -Ec "$EXPECTED" || true)
  echo "$n: $total path(s) in its last Failed result, $nexp expected"
  if [ -n "$odd" ]; then
    UNEXPECTED=1
    echo "$odd" | head -20 | sed 's/^/    UNEXPECTED  /'
    nodd=$(echo "$odd" | wc -l | tr -d ' ')
    [ "$nodd" -gt 20 ] && echo "    ... and $((nodd - 20)) more"
  fi
done
echo
echo "Will re-initialise, in this order: ${NODES[*]}"
if [ $APPLY -eq 0 ]; then
  echo "(plan only; add --apply to do it)"
  exit 0
fi

if [ $UNEXPECTED -eq 1 ] && [ $ACCEPT -eq 0 ]; then
  echo "refusing: paths outside the expected list changed. Look at them (the aide-<fileintegrity>-<node>-failed ConfigMaps)," >&2
  echo "and if they are intended, run again with --accept-unexpected" >&2
  exit 1
fi

probe() { oc get fileintegritynodestatuses -n "$NS" -o json | jq -r --arg n "$1" \
  '.items[] | select(.nodeName==$n) | "\(.lastResult.condition) \(.lastResult.lastProbeTime)"'; }

fail=0
for n in "${NODES[@]}"; do
  before=$(probe "$n")
  if [ -z "$before" ]; then echo "$n: no FileIntegrityNodeStatus, skipping"; fail=1; continue; fi
  before_t=${before#* }
  echo "== $n (was: $before)"
  oc annotate fileintegrity "$FI" -n "$NS" "file-integrity.openshift.io/re-init=$n" --overwrite >/dev/null || { fail=1; continue; }
  end=$((SECONDS+TIMEOUT)); ok=0
  while [ $SECONDS -lt $end ]; do
    sleep 10
    ann=$(oc get fileintegrity "$FI" -n "$NS" -o json | jq -r '.metadata.annotations["file-integrity.openshift.io/re-init"] // ""')
    now=$(probe "$n"); cond=${now%% *}; t=${now#* }
    # Done: the operator took the annotation, and the node has a newer, good result.
    if [ -z "$ann" ] && [ "$cond" = Succeeded ] && [ "$t" != "$before_t" ]; then ok=1; break; fi
  done
  if [ $ok -eq 1 ]; then
    echo "   $n: Succeeded at $t"
  else
    echo "   $n: NOT done after ${TIMEOUT}s (annotation='${ann:-cleared}', status='$now'); stopping so nothing is replaced" >&2
    exit 1
  fi
done

echo
oc get fileintegritynodestatuses -n "$NS" -o json | jq -r '.items[] | "  \(.nodeName)\t\(.lastResult.condition)"' | sort | column -t -s$'\t'
exit $fail
