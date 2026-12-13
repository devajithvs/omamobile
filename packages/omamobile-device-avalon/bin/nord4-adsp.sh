#!/bin/sh
# /usr/local/sbin/nord4-adsp.sh — start the ADSP once the root filesystem is mounted.
#
# The kernel autoboots the ADSP from qcom_q6v5_pas at probe time, before the root
# exists, so request_firmware() for adsp2.mdt returns -ENOENT and remoteproc stays
# offline (F0083). The blobs are on the server root in /lib/firmware (the phone's
# own set, never committed) and readable only after local-fs. Writing "start" now
# loads them; qcom_battmgr's charger protection domain then resolves and
# charge-ceiling.service has a control to write.
#
# Run by nord4-adsp.service: oneshot, ordered before charge-ceiling.service. It
# does not stage firmware and writes no battery attribute: it starts the remoteproc
# and waits for the battmgr control to answer.

export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

log() {
	printf '%s\n' "nord4: adsp: $*" > /dev/kmsg 2>/dev/null
	printf '%s\n' "nord4: adsp: $*"
}

# 1. The ADSP by name: the remoteproc index depends on the DT's probe order.
rproc=
for d in /sys/class/remoteproc/remoteproc*; do
	[ -r "$d/name" ] || continue
	if [ "$(cat "$d/name")" = adsp ]; then
		rproc=$d
		break
	fi
done
if [ -z "$rproc" ]; then
	log "no adsp remoteproc in /sys/class/remoteproc"
	exit 1
fi

fw=$(cat "$rproc/firmware" 2>/dev/null)
if [ -z "$fw" ] || [ ! -s "/lib/firmware/$fw" ]; then
	log "$rproc: firmware ${fw:-unset} is not in /lib/firmware"
	exit 1
fi

# 2. Start it. The sysfs store is synchronous, so the state read afterwards is the
# result. Retry briefly for a driver that has not finished probing yet.
state=$(cat "$rproc/state" 2>/dev/null)
log "$rproc: firmware=$fw state=$state"
if [ "$state" != running ]; then
	attempt=1
	while :; do
		printf 'start\n' > "$rproc/state" 2>/dev/null
		state=$(cat "$rproc/state" 2>/dev/null)
		[ "$state" = running ] && break
		if [ "$attempt" -ge 6 ]; then
			log "$rproc: start failed, state=${state:-unreadable}"
			exit 1
		fi
		attempt=$((attempt + 1))
		sleep 5
	done
	log "$rproc: $fw running"
fi

# 3. Wait for the battmgr battery object. Until its charger protection domain
# resolves every attribute answers -EAGAIN, and the ceiling has nothing to write.
ctrl=/sys/class/power_supply/qcom-battmgr-bat/charge_behaviour
waited=0
while :; do
	v=$(cat "$ctrl" 2>/dev/null)
	if [ -n "$v" ]; then
		log "battmgr: charge_behaviour=$v after ${waited}s"
		exit 0
	fi
	if [ "$waited" -ge 120 ]; then
		log "battmgr: $ctrl does not answer after ${waited}s"
		exit 1
	fi
	sleep 2
	waited=$((waited + 2))
done
