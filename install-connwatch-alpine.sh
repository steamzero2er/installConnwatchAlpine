#!/bin/sh
set -eu

# Alpine Linux/OpenRC connection monitor installer.
# Defaults: eth0, TCP+UDP session limit 500, check every 180 seconds.
IFACE=${CONNWATCH_IFACE:-eth0}
LIMIT=${CONNWATCH_LIMIT:-500}
INTERVAL=${CONNWATCH_INTERVAL:-180}
TCP_IDLE=${CONNWATCH_TCP_IDLE:-600}
UDP_IDLE=${CONNWATCH_UDP_IDLE:-120}

fail() {
    echo "connwatch installer: $*" >&2
    exit 1
}

[ "$(id -u)" -eq 0 ] || fail "run as root"
[ -f /etc/alpine-release ] || fail "this installer requires Alpine Linux"
command -v apk >/dev/null 2>&1 || fail "apk was not found"
command -v rc-service >/dev/null 2>&1 || fail "OpenRC was not found"
command -v rc-update >/dev/null 2>&1 || fail "OpenRC rc-update was not found"
[ -d "/sys/class/net/$IFACE" ] || fail "network interface '$IFACE' was not found"

case "$IFACE" in
    ""|*[!a-zA-Z0-9_.:-]*) fail "invalid interface name: $IFACE" ;;
esac
for number in "$LIMIT" "$INTERVAL" "$TCP_IDLE" "$UDP_IDLE"; do
    case "$number" in
        ""|*[!0-9]*) fail "limit and time values must be positive integers" ;;
    esac
    [ "$number" -gt 0 ] || fail "limit and time values must be greater than zero"
done

# tcpdump captures locally and sends no probes.
apk add --no-cache tcpdump

if [ -x /etc/init.d/connwatch ]; then
    rc-service connwatch stop >/dev/null 2>&1 || true
fi

install -d -m 755 /usr/local/libexec /usr/local/sbin
cat > /etc/connwatch.conf <<EOF
IFACE='$IFACE'
LIMIT='$LIMIT'
INTERVAL='$INTERVAL'
TCP_IDLE='$TCP_IDLE'
UDP_IDLE='$UDP_IDLE'
EOF
chmod 600 /etc/connwatch.conf

cat > /usr/local/libexec/connwatch.awk <<'AWK'
BEGIN {
  while ((getline line < STATE) > 0) {
    n = split(line, f, "\t")
    if (n >= 6) {
      key = f[1] SUBSEP f[2] SUBSEP f[3]
      last[key] = f[4] + 0
      fin1[key] = f[5] + 0
      fin2[key] = f[6] + 0
    }
  }
  close(STATE)
  printf "" > TMP
  close(TMP)
}
function endpoint(s, a, n, i, host, port) {
  gsub(/^\[/, "", s)
  gsub(/\]/, "", s)
  n = split(s, a, ".")
  if (n < 2) return ""
  port = a[n]
  host = a[1]
  for (i = 2; i < n; i++) host = host "." a[i]
  return host "|" port
}
{
  n = split($0, packet, " > ")
  if (n < 2) next

  src = packet[1]
  sub(/^[0-9.]+ IP6? /, "", src)
  dst = packet[2]
  sub(/: .*/, "", dst)
  src = endpoint(src)
  dst = endpoint(dst)
  if (src == "" || dst == "") next

  if (index($0, "Flags [") > 0) proto = "T"
  else if (index($0, "UDP,") > 0) proto = "U"
  else next

  if (src <= dst) {
    first = src
    second = dst
    side = 1
  } else {
    first = dst
    second = src
    side = 2
  }
  key = proto SUBSEP first SUBSEP second
  timestamp = $1 + 0
  if (timestamp <= 0) timestamp = systime()
  last[key] = timestamp

  if (proto == "T" && index($0, "Flags [") > 0) {
    flags = $0
    sub(/^.*Flags \[/, "", flags)
    sub(/\].*$/, "", flags)
    if (index(flags, "R") > 0) {
      delete last[key]
      delete fin1[key]
      delete fin2[key]
    } else if (index(flags, "F") > 0) {
      if (side == 1) fin1[key] = 1
      else fin2[key] = 1
      if (fin1[key] && fin2[key]) {
        delete last[key]
        delete fin1[key]
        delete fin2[key]
      }
    }
  }
}
END {
  now = systime()
  count = 0
  for (key in last) {
    split(key, f, SUBSEP)
    ttl = (f[1] == "T" ? TCP_IDLE : UDP_IDLE)
    if (now - last[key] >= ttl) {
      delete last[key]
      delete fin1[key]
      delete fin2[key]
      continue
    }
    printf "%s\t%s\t%s\t%.3f\t%d\t%d\n", \
      f[1], f[2], f[3], last[key], fin1[key], fin2[key] >> TMP
    count++
  }
  close(TMP)
  print count > COUNT
  close(COUNT)
}
AWK

cat > /usr/local/sbin/connwatch.sh <<'SH'
#!/bin/sh
set -eu
. /etc/connwatch.conf

command -v tcpdump >/dev/null 2>&1 || exit 1
command -v awk >/dev/null 2>&1 || exit 1
command -v timeout >/dev/null 2>&1 || exit 1
command -v reboot >/dev/null 2>&1 || exit 1

STATE=/run/connwatch.state
COUNT=/run/connwatch.count
TMP=/run/connwatch.state.new
[ -f "$STATE" ] || : > "$STATE"

while :; do
  timeout "$INTERVAL" tcpdump -tt -nn -l -i "$IFACE" 'tcp or udp' 2>/dev/null |
    awk -v STATE="$STATE" -v COUNT="$COUNT" -v TMP="$TMP" \
      -v TCP_IDLE="$TCP_IDLE" -v UDP_IDLE="$UDP_IDLE" \
      -f /usr/local/libexec/connwatch.awk

  mv -f "$TMP" "$STATE"
  count=$(cat "$COUNT" 2>/dev/null || true)
  [ -n "$count" ] || count=0
  printf '%s TCP+UDP sessions=%s limit=%s\n' \
    "$(date '+%F %T')" "$count" "$LIMIT" >> /var/log/connwatch.log

  if [ "$count" -gt "$LIMIT" ]; then
    printf '%s Limit exceeded; rebooting VPS\n' \
      "$(date '+%F %T')" >> /var/log/connwatch.log
    reboot
    sleep 30
  fi
done
SH
chmod 755 /usr/local/sbin/connwatch.sh

cat > /etc/init.d/connwatch <<'OPENRC'
#!/sbin/openrc-run
command="/usr/local/sbin/connwatch.sh"
command_background="yes"
pidfile="/run/connwatch.pid"
output_log="/var/log/connwatch-service.log"
error_log="/var/log/connwatch-service.log"

depend() {
    need net
}
OPENRC
chmod 755 /etc/init.d/connwatch

rc-update add connwatch default
rc-service connwatch start

echo "connwatch installed and started."
echo "Config: /etc/connwatch.conf"
echo "Metrics: /var/log/connwatch.log"
echo "Service log: /var/log/connwatch-service.log"
echo "The first count is written after $INTERVAL seconds."