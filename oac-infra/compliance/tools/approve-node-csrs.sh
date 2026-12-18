#!/usr/bin/env bash
# Approve the CSRs of nodes you are adding, and nothing else (runbook 13.5).
#
#   KUBECONFIG=... compliance/tools/approve-node-csrs.sh node-a node-b           # plan
#   KUBECONFIG=... compliance/tools/approve-node-csrs.sh --apply node-a node-b
#   KUBECONFIG=... compliance/tools/approve-node-csrs.sh --apply --wait node-a   # until node-a is Ready
#
# A UPI worker has no Machine object, so machine-approver will not approve it.
# It sends two CSRs: a client one (signer kube-apiserver-client-kubelet,
# requestor the machine-config-operator's node-bootstrapper account), then,
# once that is approved, a serving one (signer kubelet-serving, requestor
# system:node:<name>). The second only appears after the first, hence --wait.
#
# A pending CSR is approved only when ALL of these hold; anything else is
# listed and left alone:
#   - the node name is one you passed on the command line;
#   - the signer and requestor are the ones above for that kind of CSR;
#   - the request itself says CN=system:node:<name>, O=system:nodes (read from
#     the request's contents, not from the CSR's username field);
#   - a serving request carries no SAN other than that node's hostname and IPs
#     on the node's own InternalIP (once the node object exists).
# Never approves for a name you did not pass, so a stray or hostile CSR cannot
# ride along.
#
# Why this is not `oc get csr -o name | xargs oc adm certificate approve`: that
# approves every pending CSR, whoever sent it, and an approved CSR is a signed
# kubelet certificate: the cluster then treats that holder as a node, with a
# node's access to pods, secrets mounted on it and the kubelet API. This script
# is where the cluster decides which devices may join it, so it is a compliance
# control and not only a convenience: NIST SP 800-171 3.5.1 and 3.5.2 (identify
# and authenticate devices before access) and 3.1.1 (limit system access to
# authorized devices). It approves a certificate only for a node an operator
# named, and the decision is read from the signed request itself. Do not
# replace it with the one-liner. compliance/tools/test-approve-node-csrs.sh checks that
# it still refuses what it should.
set -uo pipefail

APPLY=0; WAIT=0; TIMEOUT=1800; NODES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --apply) APPLY=1 ;;
    --wait) WAIT=1 ;;
    --timeout) shift; TIMEOUT="$1" ;;
    -h|--help) sed -n '2,35p' "$0"; exit 0 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) NODES+=("$(echo "$1" | tr 'A-Z' 'a-z')") ;;
  esac
  shift
done
[ ${#NODES[@]} -gt 0 ] || { echo "name the node(s) you are adding" >&2; exit 2; }
command -v oc >/dev/null && command -v jq >/dev/null && command -v openssl >/dev/null || { echo "needs oc, jq and openssl" >&2; exit 2; }
oc whoami >/dev/null 2>&1 || { echo "not logged in (KUBECONFIG=${KUBECONFIG:-unset})" >&2; exit 2; }

BOOT_SA="system:serviceaccount:openshift-machine-config-operator:node-bootstrapper"

is_listed() { local n; for n in "${NODES[@]}"; do [ "$n" = "$1" ] && return 0; done; return 1; }

# Prints "approve <name>" or "leave <name> <reason>" for each pending CSR.
decide() {
  oc get csr -o json | jq -r '.items[] | select((.status.certificate // "") == "" and ((.status.conditions // []) | length) == 0)
      | [.metadata.name, .spec.signerName, .spec.username, .spec.request] | @tsv' |
  while IFS=$'\t' read -r name signer user req; do
    pem=$(echo "$req" | base64 -d 2>/dev/null)
    subj=$(echo "$pem" | openssl req -noout -subject -nameopt multiline 2>/dev/null)
    cn=$(echo "$subj" | sed -n 's/^ *commonName *= *//p')
    org=$(echo "$subj" | sed -n 's/^ *organizationName *= *//p')
    host=${cn#system:node:}
    if [ -z "$cn" ] || [ "$host" = "$cn" ]; then echo "leave $name CN='$cn' is not system:node:<name>"; continue; fi
    if ! is_listed "$host"; then echo "leave $name node '$host' is not one you named"; continue; fi
    if [ "$org" != "system:nodes" ]; then echo "leave $name O='$org' is not system:nodes"; continue; fi
    case "$signer" in
      kubernetes.io/kube-apiserver-client-kubelet)
        [ "$user" = "$BOOT_SA" ] || { echo "leave $name client CSR from '$user', not node-bootstrapper"; continue; } ;;
      kubernetes.io/kubelet-serving)
        [ "$user" = "system:node:$host" ] || { echo "leave $name serving CSR from '$user', not system:node:$host"; continue; }
        ip=$(oc get node "$host" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}' 2>/dev/null)
        sans=$(echo "$pem" | openssl req -noout -text 2>/dev/null | grep -A1 'Subject Alternative Name' | tail -1 | tr ',' '\n' | sed 's/^ *//')
        bad=""
        while IFS= read -r san; do
          [ -z "$san" ] && continue
          case "$san" in
            "DNS:$host"|"DNS:$host."*) ;;
            "IP Address:$ip") [ -n "$ip" ] || bad="$san" ;;
            *) bad="$san" ;;
          esac
          [ -n "$bad" ] && break
        done <<< "$sans"
        [ -z "$bad" ] || { echo "leave $name serving CSR has SAN '$bad' (node IP '${ip:-unknown}')"; continue; } ;;
      *) echo "leave $name signer '$signer' is not a node CSR signer"; continue ;;
    esac
    echo "approve $name $host ($signer)"
  done
}

pass() {
  local out; out=$(decide)
  [ -n "$out" ] || { echo "no pending CSRs"; return 0; }
  echo "$out" | sed 's/^/  /'
  if [ $APPLY -eq 1 ]; then
    echo "$out" | awk '$1=="approve"{print $2}' | while read -r c; do oc adm certificate approve "$c" >/dev/null && echo "  approved $c"; done
  fi
}

if [ $APPLY -eq 0 ]; then pass; echo "(plan only; add --apply)"; exit 0; fi
if [ $WAIT -eq 0 ]; then pass; exit 0; fi

end=$((SECONDS+TIMEOUT))
while [ $SECONDS -lt $end ]; do
  pass
  ready=1
  for n in "${NODES[@]}"; do
    st=$(oc get node "$n" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)
    [ "$st" = True ] || ready=0
  done
  if [ $ready -eq 1 ] && [ -z "$(decide | grep '^approve')" ]; then echo "all named nodes Ready, nothing left to approve"; exit 0; fi
  sleep 20
done
echo "timed out after ${TIMEOUT}s" >&2; exit 1
