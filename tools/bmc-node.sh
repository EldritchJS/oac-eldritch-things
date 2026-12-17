#!/usr/bin/env bash
# Read and drive one node over its BMC's Redfish API (runbook 13.4, 13.7).
#
#   tools/bmc-node.sh --bmc 10.2.22.62 --node MOC-R4PCC06U03-N02 status
#   tools/bmc-node.sh --bmc ... --node ... boot-disk-once      # one-time UEFI Hard Disk override
#   tools/bmc-node.sh --bmc ... --node ... boot-clear         # cancel the override
#   tools/bmc-node.sh --bmc ... --node ... poweroff           # GracefulShutdown
#
# Every action first reads the system's HostName and refuses unless it matches
# --node (case-insensitive), so a wrong address cannot act on another machine.
# 'status' changes nothing. The password is never printed or put on a command
# line: give it as BMC_PASS, or --pass-file FILE --pass-line N (the first word
# of that line is used). User is root unless BMC_USER is set.
set -uo pipefail

BMC=""; NODE=""; PF=""; PL=1; ACTION=""
while [ $# -gt 0 ]; do
  case "$1" in
    --bmc) shift; BMC="$1" ;;
    --node) shift; NODE="$1" ;;
    --pass-file) shift; PF="$1" ;;
    --pass-line) shift; PL="$1" ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    status|boot-disk-once|boot-clear|poweroff) ACTION="$1" ;;
    *) echo "unknown argument $1" >&2; exit 2 ;;
  esac
  shift
done
[ -n "$BMC" ] && [ -n "$NODE" ] && [ -n "$ACTION" ] || { echo "need --bmc, --node and an action" >&2; exit 2; }
command -v curl >/dev/null && command -v jq >/dev/null || { echo "needs curl and jq" >&2; exit 2; }
if [ -z "${BMC_PASS:-}" ] && [ -n "$PF" ]; then BMC_PASS=$(sed -n "${PL}p" "$PF" | awk '{print $1}'); fi
[ -n "${BMC_PASS:-}" ] || { echo "no password: set BMC_PASS or --pass-file/--pass-line" >&2; exit 2; }

# The password goes in via a curl config on stdin, not argv.
rf() { # method path [json]
  local m=$1 p=$2 d=${3:-}
  printf 'user = "%s:%s"\n' "${BMC_USER:-root}" "$BMC_PASS" |
    curl -sk -K - -X "$m" -H 'Content-Type: application/json' ${d:+-d "$d"} --max-time 30 \
         -w '\n%{http_code}' "https://$BMC$p"
}
get() { local o; o=$(rf GET "$1") || return 1; [ "${o##*$'\n'}" = 200 ] || { echo "GET $1 -> HTTP ${o##*$'\n'}" >&2; return 1; }; printf '%s' "${o%$'\n'*}"; }

SYS_PATH=$(get /redfish/v1/Systems | jq -r '.Members[0]."@odata.id"') || { echo "cannot reach the BMC at $BMC" >&2; exit 1; }
SYS=$(get "$SYS_PATH") || exit 1
host=$(echo "$SYS" | jq -r '.HostName // ""')
power=$(echo "$SYS" | jq -r '.PowerState // ""')
want=$(echo "$NODE" | tr 'A-Z' 'a-z'); have=$(echo "$host" | tr 'A-Z' 'a-z')
echo "BMC $BMC: HostName='$host' PowerState=$power Boot override: $(echo "$SYS" | jq -r '.Boot | "\(.BootSourceOverrideEnabled) -> \(.BootSourceOverrideTarget) (\(.BootSourceOverrideMode))"')"
if [ "$have" != "$want" ] && [ "${have%%.*}" != "$want" ]; then
  echo "refusing: HostName '$host' is not '$NODE'. Check the BMC address." >&2; exit 1
fi
[ "$ACTION" = status ] && exit 0

patch() { local o; o=$(rf PATCH "$SYS_PATH" "$1"); case "${o##*$'\n'}" in 200|202|204) return 0;; *) echo "PATCH -> HTTP ${o##*$'\n'}: ${o%$'\n'*}" >&2; return 1;; esac; }
case "$ACTION" in
  boot-disk-once)
    patch '{"Boot":{"BootSourceOverrideTarget":"Hdd","BootSourceOverrideEnabled":"Once","BootSourceOverrideMode":"UEFI"}}' || exit 1 ;;
  boot-clear)
    patch '{"Boot":{"BootSourceOverrideEnabled":"Disabled"}}' || exit 1 ;;
  poweroff)
    [ "$power" = On ] || { echo "already $power, nothing to do"; exit 0; }
    o=$(rf POST "$SYS_PATH/Actions/ComputerSystem.Reset" '{"ResetType":"GracefulShutdown"}')
    case "${o##*$'\n'}" in 200|202|204) ;; *) echo "reset -> HTTP ${o##*$'\n'}" >&2; exit 1;; esac
    for i in $(seq 1 30); do
      sleep 5; p=$(get "$SYS_PATH" | jq -r .PowerState); [ "$p" = Off ] && { echo "PowerState: Off"; exit 0; }
    done
    echo "still $p after 150s; not forcing it" >&2; exit 1 ;;
esac
echo "after: $(get "$SYS_PATH" | jq -r '"PowerState=\(.PowerState) Boot override: \(.Boot.BootSourceOverrideEnabled) -> \(.Boot.BootSourceOverrideTarget)"')"
