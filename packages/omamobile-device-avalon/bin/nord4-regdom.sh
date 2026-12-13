#!/bin/sh
# Set the Wi-Fi user regulatory domain from /etc/nord4/wifi-country.
#
# Why (F0570): the boot's global domain is the world one (country 00), so the
# 5 GHz rules are passive-scan only until a user domain is set. ath11k is a
# self-managed wiphy and this kernel has CONFIG_ATH_REG_DYNAMIC_USER_REG_HINTS
# off, so the domain is cfg80211's global one; the driver keeps the firmware's
# own regd, and the firmware's rejection of an AP's country IE (ETIMEDOUT/EINVAL
# pair in dmesg) is handled by ath11k, which retains that regd.
#
# /etc/nord4/wifi-country holds the two-letter code; first-boot provisioning
# (ADR-0022 point 6) may replace it. Run by nord4-regdom.service.
set -eu

F=/etc/nord4/wifi-country
[ -s "$F" ] || exit 0
c=$(cat "$F")
case "$c" in
	[A-Z][A-Z]) ;;
	*) echo "nord4-regdom: $F is not a two-letter country code" >&2; exit 1 ;;
esac
exec /sbin/iw reg set "$c"
