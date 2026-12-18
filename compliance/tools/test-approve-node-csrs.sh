#!/usr/bin/env bash
# Check that approve-node-csrs.sh approves what it should and, more to the
# point, refuses what it should. No cluster needed: a fake `oc` serves canned
# CSRs and records what would be approved. The certificate requests are real
# (made with openssl), because the script reads the request itself.
#
#   compliance/tools/test-approve-node-csrs.sh
#
# Needs bash, jq and openssl. Exit 0 if every case behaves, 1 otherwise.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/approve-node-csrs.sh"
command -v jq >/dev/null && command -v openssl >/dev/null || { echo "needs jq and openssl" >&2; exit 2; }

W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
BOOT=system:serviceaccount:openshift-machine-config-operator:node-bootstrapper
NODE_IP=10.0.0.5

# mkcsr <file> <subject> [SAN list for -addext]  -> a PEM request
mkcsr() {
  local out=$1 subj=$2 san=${3:-}
  openssl req -new -newkey rsa:2048 -nodes -keyout "$W/k.pem" -subj "$subj" \
    ${san:+-addext "subjectAltName=$san"} -out "$out" 2>/dev/null
}

# add <name> <signer> <username> <pemfile>  -> one pending CSR in items.json
: > "$W/items"
add() {
  jq -n --arg n "$1" --arg s "$2" --arg u "$3" --arg r "$(base64 < "$4" | tr -d '\n')" \
    '{metadata:{name:$n}, spec:{signerName:$s, username:$u, request:$r}, status:{}}' >> "$W/items"
}
CLIENT=kubernetes.io/kube-apiserver-client-kubelet
SERVING=kubernetes.io/kubelet-serving

mkcsr "$W/a.pem" "/O=system:nodes/CN=system:node:node-a";                    add c-ok-client   $CLIENT  "$BOOT" "$W/a.pem"
mkcsr "$W/b.pem" "/O=system:nodes/CN=system:node:node-a";                    add c-wrong-user  $CLIENT  "system:admin" "$W/b.pem"
mkcsr "$W/c.pem" "/O=system:nodes/CN=system:node:node-b";                    add c-unnamed     $CLIENT  "$BOOT" "$W/c.pem"
mkcsr "$W/d.pem" "/O=system:masters/CN=system:node:node-a";                  add c-wrong-org   $CLIENT  "$BOOT" "$W/d.pem"
mkcsr "$W/e.pem" "/O=system:nodes/CN=node-a";                                add c-not-node-cn $CLIENT  "$BOOT" "$W/e.pem"
mkcsr "$W/f.pem" "/O=system:nodes/CN=system:node:node-a" "DNS:node-a,IP:$NODE_IP"; add s-ok-serving   $SERVING "system:node:node-a" "$W/f.pem"
mkcsr "$W/g.pem" "/O=system:nodes/CN=system:node:node-a" "DNS:node-a,DNS:evil.example"; add s-extra-san $SERVING "system:node:node-a" "$W/g.pem"
mkcsr "$W/h.pem" "/O=system:nodes/CN=system:node:node-a" "DNS:node-a,IP:10.9.9.9"; add s-wrong-ip   $SERVING "system:node:node-a" "$W/h.pem"
mkcsr "$W/i.pem" "/O=system:nodes/CN=system:node:node-a" "DNS:node-a";       add s-wrong-user  $SERVING "system:node:node-b" "$W/i.pem"
mkcsr "$W/j.pem" "/O=system:nodes/CN=system:node:node-a";                    add c-bad-signer  example.com/other "$BOOT" "$W/j.pem"
# A CSR that is already approved must not be listed at all.
jq -n --arg r "$(base64 < "$W/a.pem" | tr -d '\n')" --arg s "$CLIENT" --arg u "$BOOT" \
  '{metadata:{name:"c-done"}, spec:{signerName:$s, username:$u, request:$r}, status:{conditions:[{type:"Approved"}]}}' >> "$W/items"

jq -s '{items: .}' "$W/items" > "$W/csrs.json"

mkdir "$W/bin"
cat > "$W/bin/oc" <<EOF
#!/usr/bin/env bash
case "\$1 \$2" in
  "whoami "*)  exit 0 ;;
  "get csr")   cat "$W/csrs.json"; exit 0 ;;
  "get node")  echo "$NODE_IP"; exit 0 ;;
  "adm certificate") echo "\$4" >> "$W/approved"; exit 0 ;;
esac
echo "fake oc: unexpected: \$*" >&2; exit 1
EOF
chmod +x "$W/bin/oc"

export PATH="$W/bin:$PATH" KUBECONFIG=/dev/null
fail=0
expect() { # name  want(approve|leave|absent)
  local line; line=$(grep -F " $1 " <<<"$OUT" | head -1)
  case "$2" in
    approve) [[ $line == *"approve $1"* ]] && echo "ok    $1 is approved" || { echo "FAIL  $1 should be approved, got: ${line:-nothing}"; fail=1; } ;;
    leave)   [[ $line == *"leave $1"* ]]   && echo "ok    $1 is left alone" || { echo "FAIL  $1 should be left alone, got: ${line:-nothing}"; fail=1; } ;;
    absent)  [ -z "$line" ] && echo "ok    $1 is not listed" || { echo "FAIL  $1 should not be listed, got: $line"; fail=1; } ;;
  esac
}

echo "== plan (nothing may be approved)"
OUT=$("$SCRIPT" node-a 2>&1)
rm -f "$W/approved"
expect c-ok-client approve
expect s-ok-serving approve
expect c-wrong-user leave
expect c-unnamed leave
expect c-wrong-org leave
expect c-not-node-cn leave
expect s-extra-san leave
expect s-wrong-ip leave
expect s-wrong-user leave
expect c-bad-signer leave
expect c-done absent
[ ! -e "$W/approved" ] && echo "ok    plan approved nothing" || { echo "FAIL  plan approved: $(cat "$W/approved")"; fail=1; }

echo "== --apply (only the two good ones may be approved)"
"$SCRIPT" --apply node-a >/dev/null 2>&1
got=$(sort "$W/approved" 2>/dev/null | tr '\n' ' ')
[ "$got" = "c-ok-client s-ok-serving " ] && echo "ok    approved exactly: $got" || { echo "FAIL  approved: '${got:-nothing}'"; fail=1; }

echo "== a node you did not name is never approved"
rm -f "$W/approved"
"$SCRIPT" --apply node-z >/dev/null 2>&1
[ ! -e "$W/approved" ] && echo "ok    node-z: nothing approved" || { echo "FAIL  node-z approved: $(cat "$W/approved")"; fail=1; }

[ $fail -eq 0 ] && echo "All checks passed." || echo "FAILED"
exit $fail
