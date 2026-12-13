#!/bin/sh
# /usr/lib/nord4/nord4-modem-provision.sh -- put the modem and the SIM where the network can use them.
#
# Three host actions the modem needs and never does by itself on this firmware:
#
#   1. `DMS Set Operating Mode online` -- the modem idles in power-save (once
#      'shutting-down'); with no host action NAS never scans and the serving
#      system stays `not-registered` (2026-11-29 on the release candidate).
#   2. `UIM Change Provisioning Session` for primary-gw-provisioning on slot 1
#      with the card's own USIM AID -- without it the app stays 'detected' and
#      never reaches 'ready' (F0535), and with it SMS lands and calls ring (F0536).
#   3. A bounded wait for `Registration state: 'registered'` so the boot has a
#      deterministic point at which the network is up.
#
# The AID is read from the card on every run and never stored or logged: it
# identifies the operator's app, not the owner, but SIM data stays out of git and
# the journal anyway. A PIN is never entered or guessed.
#
# Run by nord4-modem-provision.service (Before=ModemManager). Exit 0 when the
# modem is online and the wait ended, whatever the registration state; 1 only when
# there is no card or no USIM AID. On a kernel without the MPSS node it returns at
# once, so the unit does not hold the boot open (2026-11-25b daily).
set -u
Q="qmicli -d qrtr://0"
log() { printf '%s\n' "nord4-modem-provision: $*"; }

if [ ! -e /sys/bus/platform/devices/4080000.remoteproc ]; then
	log "no MPSS node on this kernel; nothing to do"
	exit 0
fi

card=
i=0
while [ "$i" -lt 30 ]; do
	card=$(timeout 10 $Q --uim-get-card-status 2>/dev/null)
	case "$card" in
	*"Card state: 'present'"*) break ;;
	esac
	sleep 2
	i=$((i + 1))
done
case "$card" in
*"Card state: 'present'"*) ;;
*) log "no present card after 60 s; leaving the modem to ModemManager"; exit 1 ;;
esac

# 1. online, before anything else: a modem in power-save answers UIM but never scans.
out=$(timeout 20 $Q --dms-set-operating-mode=online 2>&1)
[ $? -eq 0 ] && log "modem online" || log "dms-set-operating-mode=online failed: $(printf '%s' "$out" | tail -1)"

if printf '%s\n' "$card" | grep -qE "UPIN state: '(enabled-not-verified|blocked|permanently-blocked)'|PIN1 state: '(enabled-not-verified|blocked|permanently-blocked)'"; then
	log "the card requires a PIN; not entering or guessing one"
	exit 0
fi

# 2. the provisioning session, only when the app has not reached 'ready'.
if printf '%s\n' "$card" | grep -q "Application state: 'ready'"; then
	log "the USIM application is already ready; nothing to activate"
else
	aid=$(printf '%s\n' "$card" | grep -A3 "usim (2)" |
		grep -oE '([0-9A-Fa-f]{2}:){5,}[0-9A-Fa-f]{2}' | head -1)
	if [ -z "$aid" ]; then
		log "no USIM AID in the card status; not guessing one"
		exit 1
	fi
	out=$(timeout 30 $Q --uim-change-provisioning-session="slot=1,activate=yes,session-type=primary-gw-provisioning,aid=$aid" 2>&1)
	rc=$?
	if [ $rc -eq 0 ]; then
		log "activated primary-gw-provisioning on slot 1 (aid present, redacted)"
	else
		log "change-provisioning-session failed rc=$rc: $(printf '%s' "$out" | tail -2 | tr '\n' ' ')"
	fi
	sleep 3
	card=$(timeout 10 $Q --uim-get-card-status 2>/dev/null)
	case "$card" in
	*"Application state: 'ready'"*) log "the USIM application is ready" ;;
	*) log "the USIM application is still $(printf '%s\n' "$card" | grep -m1 "Application state:" | sed 's/^[[:space:]]*//')" ;;
	esac
fi

# 3. a bounded wait; the gate reads the same field.
i=0
while [ "$i" -lt 24 ]; do
	serving=$(timeout 10 $Q --nas-get-serving-system 2>/dev/null)
	case "$serving" in
	*"Registration state: 'registered'"*)
		log "registered: $(printf '%s\n' "$serving" | grep -m1 'Radio interfaces:')"
		exit 0
		;;
	esac
	sleep 5
	i=$((i + 1))
done
log "not registered after 120 s; ModemManager keeps the modem enabled"
exit 0
