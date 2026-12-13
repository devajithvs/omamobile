#!/bin/sh
# /usr/local/sbin/nord4-hotspot.sh — hostapd + dnsmasq + one masquerade rule on the
# WCN6750's spare vdev. Started and stopped by nord4-hotspot.service, which the
# image installs DISABLED (F0303, docs/plans/wireless.md).
#
# The phone's Wi-Fi is its uplink. The radio has one channel for the station and
# every AP interface at once, with equal beacon intervals (`iw list` combinations,
# F0303), so:
#   - the AP runs on a vdev of its own (default wlan1) beside the associated wlan0;
#   - when wlan0 is associated the AP takes the STA's channel and beacon_int 100,
#     which is what makes STA+AP work at all;
#   - when it is not associated the AP takes CHANNEL from /etc/nord4/hotspot.conf
#     (default 1, 2.4 GHz);
#   - 20 MHz and no ACS: a second channel or a bandwidth hostapd picks on its own
#     breaks the one combination the firmware advertises.
#
# The SSID and passphrase come from /etc/nord4/hotspot.conf, which the owner writes
# at test time (this file, the template and the repo carry no secret). They are
# substituted into the run copy under /run/nord4-hotspot (0700, files 0600) and are
# never printed: the log names the interface, the channel and the band only.
#
# usage: nord4-hotspot.sh start|stop

export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

log() {
	printf '%s\n' "nord4: hotspot: $*" > /dev/kmsg 2>/dev/null
	printf '%s\n' "nord4: hotspot: $*"
}

fail() {
	log "$*"
	exit 1
}

CONF=/etc/nord4/hotspot.conf
TEMPLATE=/etc/hostapd/nord4-hostapd.conf
NFT_TEMPLATE=/etc/nord4/hotspot.nft
RUN=/run/nord4-hotspot

# The interface names have to be readable by the stop path too, so they are read
# from the owner's file in both directions. Values that are wrong for the remove
# path simply fail and are ignored.
AP_IF=wlan1
UPLINK=wlan0
SUBNET=192.168.142
if [ -r "$CONF" ]; then
	# shellcheck disable=SC1090
	. "$CONF"
fi
AP_IF=${AP_IF:-wlan1}
UPLINK=${UPLINK:-wlan0}
SUBNET=${SUBNET:-192.168.142}

if [ "$1" = stop ]; then
	if [ -e "/sys/class/net/$AP_IF" ]; then
		ip link del "$AP_IF" 2>/dev/null && log "$AP_IF removed"
	fi
	nft delete table inet nord4_hotspot 2>/dev/null && log "nft table nord4_hotspot removed"
	rm -rf "$RUN"
	exit 0
fi
[ "$1" = start ] || fail "usage: $0 start|stop"

[ -r "$CONF" ] || fail "no $CONF: the owner's SSID and passphrase are required"
[ -n "${SSID:-}" ] || fail "$CONF sets no SSID"
[ -n "${PASSPHRASE:-}" ] || fail "$CONF sets no PASSPHRASE"
[ "${#PASSPHRASE}" -ge 8 ] || fail "PASSPHRASE is shorter than 8 characters (WPA2 minimum)"
case "$SSID$PASSPHRASE" in
*"
"*) fail "SSID or PASSPHRASE contains a newline" ;;
esac

# wlan0 appears only once the WCN6750's firmware has loaded (F0294); wait for it
# here rather than ordering the unit against a device that may never appear.
i=0
while [ "$i" -lt 50 ] && [ ! -e "/sys/class/net/$UPLINK" ]; do
	i=$((i + 1))
	sleep 0.1
done
[ -e "/sys/class/net/$UPLINK" ] || fail "$UPLINK is not present after 5 s"

# The channel: the STA's when associated (the combination's one-channel rule),
# else the owner's. The band follows the frequency; 6 GHz is the template's
# commented variant, not a path this script silently chooses.
CHANNEL=${CHANNEL:-1}
HW_MODE=g
FREQ=
if iw dev "$UPLINK" link 2>/dev/null | grep -q '^Connected'; then
	info=$(iw dev "$UPLINK" info 2>/dev/null)
	sta_chan=$(printf '%s\n' "$info" | sed -n 's/.*channel \([0-9][0-9]*\).*/\1/p' | head -n 1)
	FREQ=$(printf '%s\n' "$info" | sed -n 's/.*channel [0-9][0-9]* (\([0-9][0-9]*\) MHz).*/\1/p' | head -n 1)
	if [ -n "$sta_chan" ]; then
		CHANNEL=$sta_chan
		log "wlan0 associated: AP follows the STA on channel $CHANNEL"
	fi
else
	case "$CHANNEL" in
	1|2|3|4|5|6|7|8|9|10|11) FREQ=$((2407 + CHANNEL * 5)) ;;
	*) FREQ=$((5000 + CHANNEL * 5)) ;;
	esac
	log "wlan0 not associated: AP starts standalone on channel $CHANNEL"
fi
if [ -n "$FREQ" ]; then
	if [ "$FREQ" -lt 3000 ]; then
		HW_MODE=g
	elif [ "$FREQ" -lt 5925 ]; then
		HW_MODE=a
	else
		fail "the STA is on 6 GHz ($FREQ MHz): use the template's 6 GHz variant, not this path"
	fi
fi

mkdir -p "$RUN"
umask 077

escape() {
	printf '%s' "$1" | sed 's/[\\&|]/\\&/g'
}
sed \
	-e "s|__AP_IF__|$(escape "$AP_IF")|g" \
	-e "s|__SSID__|$(escape "$SSID")|g" \
	-e "s|__PASSPHRASE__|$(escape "$PASSPHRASE")|g" \
	-e "s|__HW_MODE__|$HW_MODE|g" \
	-e "s|__CHANNEL__|$CHANNEL|g" \
	"$TEMPLATE" >"$RUN/hostapd.conf" || fail "cannot write $RUN/hostapd.conf"
if [ "$HW_MODE" = a ]; then
	# VHT for the HE AP, and radar detection: under this regdb every 5 GHz channel
	# the radio advertises carries the radar flag (F0303), so hostapd refuses to
	# beacon on one without ieee80211h and the CAC it runs first.
	printf 'ieee80211ac=1\nieee80211h=1\n' >>"$RUN/hostapd.conf"
fi
chmod 0600 "$RUN/hostapd.conf"
[ -n "$(sed -n 's/^ssid=//p' "$RUN/hostapd.conf")" ] || fail "the run config has an empty ssid"

# The AP vdev. One interface, created on the associated or idle station interface;
# hostapd's nl80211 backend wants it to exist before it opens the config.
if [ ! -e "/sys/class/net/$AP_IF" ]; then
	iw dev "$UPLINK" interface add "$AP_IF" type __ap || fail "cannot add the AP vdev $AP_IF"
	log "AP vdev $AP_IF created"
fi
ip addr flush dev "$AP_IF" 2>/dev/null
ip addr add "$SUBNET.1/24" dev "$AP_IF" || fail "cannot address $AP_IF as $SUBNET.1/24"
ip link set "$AP_IF" up || fail "cannot bring $AP_IF up"

# dnsmasq-base only: this is the AP's DHCP and DNS, no system unit, no other config.
# Its upstream is systemd-resolved's stub on 127.0.0.53, which holds the uplink's
# lease nameservers; no public resolver is committed here.
cat >"$RUN/dnsmasq.conf" <<EOF
interface=$AP_IF
bind-interfaces
dhcp-range=$SUBNET.10,$SUBNET.200,255.255.255.0,1h
dhcp-option=3,$SUBNET.1
dhcp-option=6,$SUBNET.1
no-resolv
server=127.0.0.53
log-dhcp
EOF
chmod 0600 "$RUN/dnsmasq.conf"
/usr/sbin/dnsmasq --conf-file="$RUN/dnsmasq.conf" --pid-file="$RUN/dnsmasq.pid" ||
	fail "dnsmasq did not start on $AP_IF"

# The one NAT rule this needs. The table is this project's own, deleted first so a
# restart after a crash is not a duplicate-table error.
sed \
	-e "s|__AP_IF__|$(escape "$AP_IF")|g" \
	-e "s|__UPLINK__|$(escape "$UPLINK")|g" \
	-e "s|__SUBNET__|$(escape "$SUBNET")|g" \
	"$NFT_TEMPLATE" >"$RUN/hotspot.nft" || fail "cannot write $RUN/hotspot.nft"
chmod 0600 "$RUN/hotspot.nft"
nft delete table inet nord4_hotspot 2>/dev/null
/usr/sbin/nft -f "$RUN/hotspot.nft" || fail "nftables refused the masquerade snippet"
log "nft: masquerade $SUBNET.0/24 via $UPLINK, forwarding $AP_IF <-> $UPLINK"

log "starting hostapd on $AP_IF: channel $CHANNEL, hw_mode $HW_MODE, 20 MHz, WPA2-PSK, beacon_int 100"
exec /usr/sbin/hostapd "$RUN/hostapd.conf"
