#!/bin/sh
# /usr/local/sbin/nord4-cdsp.sh — start the CDSP once the root filesystem is mounted.
#
# qcom_q6v5_pas probes the CDSP at boot, before the root exists, so request_firmware()
# for cdsp.mdt returns -ENOENT and the remoteproc stays offline (F0131). The phone's
# own set is on the server root in /lib/firmware, readable only after local-fs, and
# the two FastRPC shells are in /usr/lib/dsp. Writing "start" now loads them; the
# FastRPC driver then creates /dev/fastrpc-cdsp, which 60-fastrpc.rules hands to the
# fastrpc group so the device user can open it without sudo.
#
# Run by nord4-cdsp.service. It starts the remoteproc and nothing else: no DSP
# program is loaded and no argument is passed to one.

export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

log() {
	printf '%s\n' "nord4: cdsp: $*" > /dev/kmsg 2>/dev/null
	printf '%s\n' "nord4: cdsp: $*"
}

# 1. The CDSP by name: the remoteproc index depends on the DT's probe order.
rproc=
for d in /sys/class/remoteproc/remoteproc*; do
	[ -r "$d/name" ] || continue
	if [ "$(cat "$d/name")" = cdsp ]; then
		rproc=$d
		break
	fi
done
if [ -z "$rproc" ]; then
	log "no cdsp remoteproc in /sys/class/remoteproc"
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

# 3. The node the FastRPC driver makes for it. Its absence means the DSP is up but
# nothing can reach it, which is worth a failed unit rather than a quiet boot.
waited=0
while [ ! -e /dev/fastrpc-cdsp ]; do
	if [ "$waited" -ge 30 ]; then
		log "$rproc: running, but /dev/fastrpc-cdsp is absent after ${waited}s"
		exit 1
	fi
	sleep 2
	waited=$((waited + 2))
done
log "$rproc: running, /dev/fastrpc-cdsp present (owner $(stat -c '%U:%G %a' /dev/fastrpc-cdsp 2>/dev/null))"
exit 0
