#!/bin/sh
# /usr/local/sbin/nord4-ufw.sh — the server's firewall policy, all or nothing.
#
# Standing orders 2026-11-15: inbound denied by default; ssh allowed everywhere
# (the USB link is the way back in); node-exporter's 9100 only on the LAN-side
# interface (wlan0) and on the tailnet interface (tailscale0), never on usb0 and
# never on a public address. The LAN's subnet is not an image fact, so the rules
# name interfaces, which is the same restriction and does not commit an address.
#
# The kernel this server can boot without the netfilter set (F0102) is the reason
# this script is transactional. ufw's `enable` applies the default deny first and
# reports success even when iptables-nft cannot load the allow rules; the result
# was an active default-deny firewall with no ssh rule, which dropped the owner's
# ssh session and left only the serial console (F0107). So:
#
#  1. a canary chain proves the kernel can load the xtables pieces the policy's
#     own rule files name (conntrack, comment, limit, LOG, REJECT) and the filter
#     and nat tables answer; if not, nothing is enabled;
#  2. every ufw command's exit code is checked, and the ssh allow is checked
#     again in the enabled status before success is reported;
#  3. any failure leaves the firewall disabled. An unarmed firewall is
#     recoverable over the network; a half-armed one is not.
#
# Run by nord4-ufw.service, which the image does not enable: on a kernel without
# the netfilter set the script refuses, and enabling the unit is a deliberate act
# on a kernel that can hold the policy.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

log() {
	printf '%s\n' "nord4: ufw: $*" > /dev/kmsg 2>/dev/null
	printf '%s\n' "nord4: ufw: $*"
}

fail() {
	/usr/sbin/ufw --force disable >/dev/null 2>&1
	log "$*"
	log "firewall left disabled"
	exit 1
}

canary=nord4-ufw-canary
/usr/sbin/iptables -w -t filter -S >/dev/null 2>&1 ||
	fail "the kernel has no usable filter table; firewall not enabled"
/usr/sbin/iptables -w -t nat -S >/dev/null 2>&1 ||
	fail "the kernel has no usable nat table; firewall not enabled"

/usr/sbin/iptables -w -F "$canary" 2>/dev/null
/usr/sbin/iptables -w -X "$canary" 2>/dev/null
/usr/sbin/iptables -w -N "$canary" 2>/dev/null || {
	log "cannot create the canary chain"; fail "canary setup failed"
}
/usr/sbin/iptables -w -A "$canary" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null &&
	/usr/sbin/iptables -w -A "$canary" -m comment --comment nord4-canary -j RETURN 2>/dev/null &&
	/usr/sbin/iptables -w -A "$canary" -m limit --limit 3/min -j LOG 2>/dev/null &&
	/usr/sbin/iptables -w -A "$canary" -j REJECT 2>/dev/null
rc=$?
/usr/sbin/iptables -w -F "$canary" 2>/dev/null
/usr/sbin/iptables -w -X "$canary" 2>/dev/null
[ "$rc" = 0 ] || fail "an xtables match or target the policy needs did not load; firewall not enabled"
log "canary rules load"

/usr/sbin/ufw --force default deny incoming >/dev/null ||
	fail "default deny failed; firewall not enabled"
/usr/sbin/ufw default allow outgoing >/dev/null ||
	fail "default allow outgoing failed; firewall not enabled"
/usr/sbin/ufw allow 22/tcp >/dev/null ||
	fail "the ssh allow rule did not load; firewall not enabled"
/usr/sbin/ufw allow in on wlan0 to any port 9100 proto tcp >/dev/null ||
	fail "the wlan0 node-exporter rule did not load; firewall not enabled"
/usr/sbin/ufw allow in on tailscale0 to any port 9100 proto tcp >/dev/null ||
	fail "the tailscale0 node-exporter rule did not load; firewall not enabled"

/usr/sbin/ufw --force enable >/dev/null || fail "enable failed; firewall not enabled"

status=$(/usr/sbin/ufw status 2>/dev/null)
printf '%s\n' "$status" | grep -q '^Status: active' ||
	fail "ufw does not report active; firewall not enabled"
for want in '22/tcp' '9100/tcp on wlan0' '9100/tcp on tailscale0'; do
	printf '%s\n' "$status" | grep -q "$want" ||
		fail "the enabled policy has no '$want' rule; firewall not enabled"
done

log "enabled: inbound default deny, 22/tcp allowed, 9100/tcp on wlan0 and tailscale0"
printf '%s\n' "$status" | sed 's/^/nord4: ufw: /'
