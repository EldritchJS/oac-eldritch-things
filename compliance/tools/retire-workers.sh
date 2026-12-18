#!/usr/bin/env bash
# Retire hub workers in the runbook's order (13.7). Hub only: the hosted
# clusters' etcd runs here.
#
#   KUBECONFIG=... compliance/tools/retire-workers.sh plan   node-a node-b     # read-only, the default
#   KUBECONFIG=... compliance/tools/retire-workers.sh cordon node-a node-b --apply
#   KUBECONFIG=... compliance/tools/retire-workers.sh move-etcd node-a node-b --apply
#   KUBECONFIG=... compliance/tools/retire-workers.sh drain  node-a node-b --apply
#   (power each off at its BMC: compliance/tools/bmc-node.sh ... poweroff, and wait for NotReady)
#   KUBECONFIG=... compliance/tools/retire-workers.sh delete-node node-a node-b --apply
#
# Name every outgoing worker on every step: cordoning all of them before any
# etcd member moves is what stops a recreated member landing on one of them.
# Each step checks what the earlier ones should have done and refuses if not:
#   move-etcd   needs every outgoing node cordoned
#   drain       needs no hosted-etcd member left on the node
#   delete-node needs the node cordoned and NotReady (the kubelet is down;
#               deleting a Node whose kubelet still runs only makes it
#               register again, uncordoned)
# It never powers anything off and never edits the two lists in 13.1; those
# are PRs.
set -uo pipefail

STEP=plan; APPLY=0; NODES=(); MEMBER_TIMEOUT=900
while [ $# -gt 0 ]; do
  case "$1" in
    plan|cordon|move-etcd|drain|delete-node) STEP="$1" ;;
    --apply) APPLY=1 ;;
    -h|--help) sed -n '2,21p' "$0"; exit 0 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) NODES+=("$1") ;;
  esac
  shift
done
[ ${#NODES[@]} -gt 0 ] || { echo "name the outgoing worker(s)" >&2; exit 2; }
command -v oc >/dev/null && command -v jq >/dev/null || { echo "needs oc and jq" >&2; exit 2; }
oc whoami >/dev/null 2>&1 || { echo "not logged in (KUBECONFIG=${KUBECONFIG:-unset})" >&2; exit 2; }

NODES_JSON=$(oc get nodes -o json)
is_out() { local n; for n in "${NODES[@]}"; do [ "$n" = "$1" ] && return 0; done; return 1; }
fail=0
bad() { echo "  FAIL  $*"; fail=1; }
ok()  { echo "  ok    $*"; }
note() { echo "  note  $*"; }

echo "== the named nodes"
for n in "${NODES[@]}"; do
  j=$(echo "$NODES_JSON" | jq -c --arg n "$n" '.items[]|select(.metadata.name==$n)')
  if [ -z "$j" ]; then bad "$n is not a node here"; continue; fi
  if echo "$j" | jq -e '.metadata.labels|has("node-role.kubernetes.io/control-plane") or has("node-role.kubernetes.io/master")' >/dev/null; then
    bad "$n is a control-plane node; this script retires workers only"; continue; fi
  ok "$n: $(echo "$j" | jq -r '[(.status.conditions[]|select(.type=="Ready").status|"Ready="+.), (if .spec.unschedulable then "cordoned" else "schedulable" end)]|join(" ")')"
done
[ $fail -eq 0 ] || { echo "stopping: fix the node names first"; exit 1; }

# Workers that stay: Ready, schedulable, not outgoing.
STAY=$(echo "$NODES_JSON" | jq -r '.items[]|select(.metadata.labels|has("node-role.kubernetes.io/worker"))
  |select((.spec.unschedulable//false)==false)
  |select([.status.conditions[]|select(.type=="Ready").status][0]=="True")|.metadata.name' | while read -r n; do is_out "$n" || echo "$n"; done)
NSTAY=$(echo "$STAY" | grep -c .)

# Hosted etcd members: pods etcd-N in clusters-*, with their node.
MEMBERS=$(oc get pods -A -o json | jq -r '.items[]|select(.metadata.namespace|startswith("clusters-"))
  |select(.metadata.name|test("^etcd-[0-9]+$"))|[.metadata.namespace,.metadata.name,.spec.nodeName]|@tsv')
echo
echo "== hosted etcd (one member per host per hosted cluster, so each cluster needs as many staying workers as members)"
for ns in $(echo "$MEMBERS" | cut -f1 | sort -u); do
  total=$(echo "$MEMBERS" | awk -F'\t' -v ns="$ns" '$1==ns' | wc -l | tr -d ' ')
  moving=$(echo "$MEMBERS" | awk -F'\t' -v ns="$ns" '$1==ns{print $3}' | while read -r h; do is_out "$h" && echo x; done | wc -l | tr -d ' ')
  line="$ns: $total members, $moving on the outgoing nodes, $NSTAY staying worker(s) available"
  if [ "$NSTAY" -lt "$total" ]; then bad "$line -- not enough workers to hold the members"; else ok "$line"; fi
done

echo
echo "== what is pinned to the outgoing nodes"
for n in "${NODES[@]}"; do
  pvs=$(oc get pv -o json | jq -r --arg n "$n" '.items[]|select([.spec.nodeAffinity.required.nodeSelectorTerms[]?.matchExpressions[]?|select(.key=="kubernetes.io/hostname" or .key=="topology.topolvm.io/node")|.values[]?]|index($n))|.spec.storageClassName' | sort | uniq -c | awk '{printf "%s x%s  ", $2,$1}')
  [ -n "$pvs" ] && note "$n has local PVs (they stay on its disk, and are unreachable while it is away): $pvs"
  pods=$(oc get pods -A --field-selector spec.nodeName="$n" -o json | jq -r '[.items[]|select((.metadata.ownerReferences//[])|map(.kind)|index("DaemonSet")|not)]|length')
  note "$n runs $pods pod(s) that a drain would evict"
  grep -q 'loki-ingester' <<<"$(oc get pods -A --field-selector spec.nodeName="$n" --no-headers 2>/dev/null)" && note "$n has a Loki ingester: terminationGracePeriodSeconds 600, so a drain waits and MCO logs 'Drain failed' every minute (13.7 step 2)"
done
# A pool is rolling a config when fewer machines are updated than exist. Not
# when Updating is True alone: a cordoned node is not ready, so the pool reports
# Updating while this script's own cordon step is in effect (seen 2026-12-18).
bad_mcp=$(oc get mcp -o json 2>/dev/null | jq -r '.items[]|select(.status.updatedMachineCount < .status.machineCount or [.status.conditions[]|select(.type=="Degraded").status][0]=="True")|.metadata.name')
[ -n "$bad_mcp" ] && bad "MachineConfigPool(s) not settled: $(echo $bad_mcp)"
notready=$(echo "$NODES_JSON" | jq -r '.items[]|select([.status.conditions[]|select(.type=="Ready").status][0]!="True")|.metadata.name' | while read -r n; do is_out "$n" || echo "$n"; done)
[ -n "$notready" ] && bad "a node that is staying is NotReady: $(echo $notready)"

echo
if [ "$STEP" = plan ]; then
  [ $fail -eq 0 ] && echo "plan: nothing blocks it. Order: cordon, move-etcd, drain, power off at the BMC, delete-node (each with --apply)" || echo "plan: blocked, see FAIL above"
  exit $fail
fi
[ $fail -eq 0 ] || { echo "refusing to run '$STEP': a check above failed"; exit 1; }
[ $APPLY -eq 1 ] || { echo "'$STEP' would run now; add --apply"; exit 0; }

cordoned() { echo "$NODES_JSON" | jq -e --arg n "$1" '.items[]|select(.metadata.name==$n)|.spec.unschedulable==true' >/dev/null; }

case "$STEP" in
  cordon)
    for n in "${NODES[@]}"; do oc adm cordon "$n"; done ;;

  move-etcd)
    members_file=$(mktemp); trap 'rm -f "$members_file"' EXIT
    for n in "${NODES[@]}"; do cordoned "$n" || { echo "refusing: $n is not cordoned. Cordon every outgoing node first." >&2; exit 1; }; done
    echo "$MEMBERS" | while IFS=$'\t' read -r ns pod host; do
      [ -n "$ns" ] && is_out "$host" && echo "$ns $pod $host"
    done > "$members_file"
    while read -r ns pod host; do
      echo "== $ns/$pod on $host"
      oc -n "$ns" delete pvc "data-$pod" --wait=false || exit 1
      oc -n "$ns" delete pod "$pod" --wait=true || exit 1
      end=$((SECONDS+MEMBER_TIMEOUT)); done_=0
      while [ $SECONDS -lt $end ]; do
        sleep 10
        newhost=$(oc -n "$ns" get pod "$pod" -o jsonpath='{.spec.nodeName}' 2>/dev/null)
        ready=$(oc -n "$ns" get pod "$pod" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)
        [ -n "$newhost" ] && [ "$ready" = True ] && ! is_out "$newhost" || continue
        h=$(oc -n "$ns" exec "$pod" -c etcd -- etcdctl --cacert /etc/etcd/tls/etcd-ca/ca.crt --cert /etc/etcd/tls/client/etcd-client.crt --key /etc/etcd/tls/client/etcd-client.key --endpoints https://localhost:2379 endpoint status --cluster -w json 2>/dev/null)
        [ -n "$h" ] || continue
        members=$(echo "$h" | jq 'length'); idx=$(echo "$h" | jq '[.[].Status.raftIndex]|(max-min)')
        want=$(oc -n "$ns" get sts etcd -o jsonpath='{.spec.replicas}')
        if [ "$members" = "$want" ] && [ "$idx" -le 2 ]; then echo "   now on $newhost; $members/$want members, raft index spread $idx"; done_=1; break; fi
      done
      [ $done_ -eq 1 ] || { echo "   NOT healthy after ${MEMBER_TIMEOUT}s; stopping before the next member" >&2; exit 1; }
    done < "$members_file"
    exit $? ;;

  drain)
    for n in "${NODES[@]}"; do
      [ -n "$(echo "$MEMBERS" | awk -F'\t' -v n="$n" '$3==n')" ] && { echo "refusing: $n still hosts an etcd member. Run move-etcd first." >&2; exit 1; }
      cordoned "$n" || oc adm cordon "$n"
      oc adm drain "$n" --ignore-daemonsets --delete-emptydir-data --timeout=3600s || exit 1
    done ;;

  delete-node)
    for n in "${NODES[@]}"; do
      cordoned "$n" || { echo "refusing: $n is not cordoned" >&2; exit 1; }
      st=$(echo "$NODES_JSON" | jq -r --arg n "$n" '.items[]|select(.metadata.name==$n)|[.status.conditions[]|select(.type=="Ready").status][0]')
      [ "$st" != True ] || { echo "refusing: $n is still Ready; power it off at the BMC and wait for NotReady first" >&2; exit 1; }
      oc delete node "$n"
    done ;;
esac
