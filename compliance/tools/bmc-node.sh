#!/usr/bin/env bash
# Read and drive one node over its BMC's Redfish API (runbook 13.4, 13.7).
#
#   compliance/tools/bmc-node.sh --bmc 10.2.22.62 --serial J1016RCB status
#   compliance/tools/bmc-node.sh --bmc ... --serial ... inventory        # read-only: CPUs, memory, NICs and link, drives
#   compliance/tools/bmc-node.sh --bmc ... --serial ... --url http://... boot-iso   # mount the ISO, boot from it once, restart
#   compliance/tools/bmc-node.sh --bmc ... --serial ... eject-media     # unmount the virtual media
#   compliance/tools/bmc-node.sh --bmc ... --node ... boot-disk-once      # one-time UEFI Hard Disk override
#   compliance/tools/bmc-node.sh --bmc ... --node ... boot-clear         # cancel the override
#   compliance/tools/bmc-node.sh --bmc ... --node ... poweroff           # GracefulShutdown
#   compliance/tools/bmc-node.sh --bmc ... --node ... forceoff           # ForceOff, for a node with no OS
#
# Every action first reads the system's HostName and serial and refuses unless
# they match --node (HostName, case-insensitive) or --serial, so a wrong address
# cannot act on another machine. A Lenovo XCC's HostName is XCC-<type>-<serial>,
# not the node's name: use --serial there.
# 'status' changes nothing. The password is never printed or put on a command
# line: give it as BMC_PASS, or --pass-file FILE --pass-line N (text after any "label:"
# of that line is used). User is root unless BMC_USER is set.
set -uo pipefail

BMC=""; NODE=""; SERIAL=""; PF=""; PL=1; ACTION=""; URL=""
while [ $# -gt 0 ]; do
  case "$1" in
    --bmc) shift; BMC="$1" ;;
    --node) shift; NODE="$1" ;;
    --serial) shift; SERIAL="$1" ;;
    --url) shift; URL="$1" ;;
    --pass-file) shift; PF="$1" ;;
    --pass-line) shift; PL="$1" ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    status|inventory|boot-disk-once|boot-iso|eject-media|boot-clear|poweroff|forceoff) ACTION="$1" ;;
    *) echo "unknown argument $1" >&2; exit 2 ;;
  esac
  shift
done
[ -n "$BMC" ] && { [ -n "$NODE" ] || [ -n "$SERIAL" ]; } && [ -n "$ACTION" ] || { echo "need --bmc, --node or --serial, and an action" >&2; exit 2; }
command -v curl >/dev/null && command -v jq >/dev/null || { echo "needs curl and jq" >&2; exit 2; }
# A line is either "label: password" / "label = password" or just the password.
if [ -z "${BMC_PASS:-}" ] && [ -n "$PF" ]; then
  BMC_PASS=$(sed -n "${PL}p" "$PF" | sed -E 's/^[^:=[:space:]]+[[:space:]]*[:=][[:space:]]*//; s/[[:space:]]+$//')
fi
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
serial=$(echo "$SYS" | jq -r '.SerialNumber // ""')
echo "BMC $BMC: HostName='$host' Serial='$serial' PowerState=$power Health=$(echo "$SYS" | jq -r '.Status.Health // "?"') Boot override: $(echo "$SYS" | jq -r '.Boot | "\(.BootSourceOverrideEnabled) -> \(.BootSourceOverrideTarget) (\(.BootSourceOverrideMode))"')"
# A Dell BMC's HostName is the node's name; a Lenovo XCC's is XCC-<type>-<serial>.
# So identity is checked against --node (the HostName) or --serial (the system's
# serial, or contained in the HostName), whichever you gave. --serial is the
# stronger check when the BMC address could be wrong: take the serial from the
# hardware record, not from this BMC.
want=$(echo "$NODE" | tr 'A-Z' 'a-z'); have=$(echo "$host" | tr 'A-Z' 'a-z')
okid=0
[ -n "$NODE" ] && { [ "$have" = "$want" ] || [ "${have%%.*}" = "$want" ]; } && okid=1
[ -n "$SERIAL" ] && { [ "$serial" = "$SERIAL" ] || grep -qF "$SERIAL" <<<"$host"; } && okid=1
if [ $okid -eq 0 ]; then
  echo "refusing: this BMC is HostName '$host', Serial '$serial'; that is not ${NODE:+node '$NODE'}${NODE:+${SERIAL:+ or }}${SERIAL:+serial '$SERIAL'}. Check the BMC address." >&2; exit 1
fi
[ "$ACTION" = status ] && exit 0

if [ "$ACTION" = inventory ]; then
  echo "$SYS" | jq -r '"CPUs: \(.ProcessorSummary.Count // "?") x \(.ProcessorSummary.Model // "?")  Memory: \(.MemorySummary.TotalSystemMemoryGiB // "?") GiB  Model: \(.Model // "?")"'
  echo "NICs:"
  for m in $(get "$SYS_PATH/EthernetInterfaces" 2>/dev/null | jq -r '.Members[]."@odata.id"'); do
    get "$m" 2>/dev/null | jq -r '"  \(.Id // .Name)  \(.MACAddress // "-")  link=\(.LinkStatus // "-")  \(.SpeedMbps // "-") Mb/s"'
  done
  echo "Drives:"
  for st in $(get "$SYS_PATH/Storage" 2>/dev/null | jq -r '.Members[]."@odata.id"'); do
    sj=$(get "$st" 2>/dev/null) || continue
    echo "$sj" | jq -r '"  controller \(.Name // .Id): \(.Drives|length) drive(s), \(.Volumes."@odata.id" // "no volumes link")"'
    vl=$(echo "$sj" | jq -r '.Volumes."@odata.id" // empty')
    [ -n "$vl" ] && for v in $(get "$vl" 2>/dev/null | jq -r '.Members[]?."@odata.id"'); do
      get "$v" 2>/dev/null | jq -r '"    VOLUME \(.Name // .Id)  \(.RAIDType // "-")  \((.CapacityBytes // 0) / 1000000000 | floor) GB"'
    done
    for d in $(echo "$sj" | jq -r '.Drives[]?."@odata.id"'); do
      get "$d" 2>/dev/null | jq -r '"    \(.Name // .Id)  \(.Model // "?")  \((.CapacityBytes // 0) / 1000000000 | floor) GB  \(.MediaType // "?")  health=\(.Status.Health // "?")"'
    done
  done
  exit 0
fi

patch() { local o; o=$(rf PATCH "$SYS_PATH" "$1"); case "${o##*$'\n'}" in 200|202|204) return 0;; *) echo "PATCH -> HTTP ${o##*$'\n'}: ${o%$'\n'*}" >&2; return 1;; esac; }
case "$ACTION" in
  boot-disk-once)
    patch '{"Boot":{"BootSourceOverrideTarget":"Hdd","BootSourceOverrideEnabled":"Once","BootSourceOverrideMode":"UEFI"}}' || exit 1 ;;
  boot-iso)
    [ -n "$URL" ] || { echo "boot-iso needs --url (an http URL the XCC can reach)" >&2; exit 2; }
    VM=/redfish/v1/Managers/1/VirtualMedia/EXT1
    rf PATCH "$VM" '{"Image":null,"Inserted":false}' >/dev/null
    o=$(rf PATCH "$VM" "{\"Image\":\"$URL\",\"Inserted\":true}"); case "${o##*$'\n'}" in 200|202|204) ;; *) echo "mount -> HTTP ${o##*$'\n'}: ${o%$'\n'*}" >&2; exit 1;; esac
    echo "virtual media: $(get "$VM" | jq -r '"Inserted=\(.Inserted) Image=\(.Image)"')"
    patch '{"Boot":{"BootSourceOverrideTarget":"Cd","BootSourceOverrideMode":"UEFI","BootSourceOverrideEnabled":"Once"}}' || exit 1
    o=$(rf POST "$SYS_PATH/Actions/ComputerSystem.Reset" '{"ResetType":"ForceRestart"}'); case "${o##*$'\n'}" in 200|202|204) echo "restart requested";; *) echo "reset -> HTTP ${o##*$'\n'}" >&2; exit 1;; esac ;;
  eject-media)
    rf PATCH /redfish/v1/Managers/1/VirtualMedia/EXT1 '{"Image":null,"Inserted":false}' >/dev/null
    echo "virtual media: $(get /redfish/v1/Managers/1/VirtualMedia/EXT1 | jq -r '"Inserted=\(.Inserted) Image=\(.Image)"')"; exit 0 ;;
  boot-clear)
    patch '{"Boot":{"BootSourceOverrideEnabled":"Disabled"}}' || exit 1 ;;
  forceoff)
    [ "$power" = On ] || { echo "already $power, nothing to do"; exit 0; }
    o=$(rf POST "$SYS_PATH/Actions/ComputerSystem.Reset" '{"ResetType":"ForceOff"}')
    case "${o##*$'\n'}" in 200|202|204) ;; *) echo "reset -> HTTP ${o##*$'\n'}" >&2; exit 1;; esac
    for _ in $(seq 1 12); do
      sleep 5; p=$(get "$SYS_PATH" | jq -r .PowerState); [ "$p" = Off ] && { echo "PowerState: Off"; exit 0; }
    done
    echo "still $p after 60s" >&2; exit 1 ;;
  poweroff)
    [ "$power" = On ] || { echo "already $power, nothing to do"; exit 0; }
    o=$(rf POST "$SYS_PATH/Actions/ComputerSystem.Reset" '{"ResetType":"GracefulShutdown"}')
    case "${o##*$'\n'}" in 200|202|204) ;; *) echo "reset -> HTTP ${o##*$'\n'}" >&2; exit 1;; esac
    for _ in $(seq 1 30); do
      sleep 5; p=$(get "$SYS_PATH" | jq -r .PowerState); [ "$p" = Off ] && { echo "PowerState: Off"; exit 0; }
    done
    echo "still $p after 150s; not forcing it" >&2; exit 1 ;;
esac
echo "after: $(get "$SYS_PATH" | jq -r '"PowerState=\(.PowerState) Boot override: \(.Boot.BootSourceOverrideEnabled) -> \(.Boot.BootSourceOverrideTarget)"')"
