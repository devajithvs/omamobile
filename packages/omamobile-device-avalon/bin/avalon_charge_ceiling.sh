#!/bin/sh
# The Avalon charging supervisor: the userspace half of ADR-0009.
#
# It owns the charge ceiling. The SOC source is the pack gauge only
# (bq27541-0, `/sys/class/power_supply/bq27541-0`), never the ADSP's battery
# object, which F0060/F0064 measured 30 points away from the pack. The only
# control is `charge_behaviour` on the battmgr OPPO variant, which the kernel
# backs with BATT_CHG_EN (battery property 24, opcode 0x31).
#
# Policy (ADR-0009 points 2-3 and 6):
#   - stop charging at STOP_SOC, resume at RESUME_SOC, both after two
#     consecutive samples SAMPLE_S apart with the same verdict;
#   - a stop must be confirmed by current_now at or near zero within
#     CONFIRM_S, a resume by positive current; a failed confirmation is
#     logged as a policy failure;
#   - never more than one transition within MIN_TRANSITION_S;
#   - a battery temperature above TEMP_MAX_C also stops charging and only
#     the hysteresis condition re-enables it;
#   - a missing gauge means the SOC is unknown: inhibit charging and log it.
#
# One-shot target (ADR-0026): `nord4-charge-full` writes a SOC into
# /run/nord4/charge-target. While that file holds 50-100, the loop stops at that
# SOC and resumes 5 points below it, and forces one resume so a pack held at the
# 45 % ceiling starts charging. The file is removed (and the policy returns to
# 45/40) on the first unplug-then-replug of the USB charger, which the loop
# watches on qcom-battmgr-usb/online. A target set while unplugged survives the
# next plug; only a plug-then-unplug-then-plug sequence reverts.
#
# Usage: avalon_charge_ceiling.sh          run the loop (a service: Restart=always)
#        avalon_charge_ceiling.sh --init   one shot for the initramfs before
#                                          switch_root: inhibit if the pack is
#                                          at or above the stop point or hot,
#                                          otherwise leave `auto`
#
# Finding F0071 records the mechanism; the first hardware test and its result
# are F0071's too. Nothing here writes a device: it reads sysfs and writes one
# power-supply attribute.

set -u

STOP_SOC=${STOP_SOC:-45}
RESUME_SOC=${RESUME_SOC:-40}
TEMP_MAX_C=${TEMP_MAX_C:-40}
SAMPLE_S=${SAMPLE_S:-30}
CONFIRM_S=${CONFIRM_S:-30}
CONFIRM_STEP_S=${CONFIRM_STEP_S:-5}
MIN_TRANSITION_S=${MIN_TRANSITION_S:-60}
# "At or near 0" and "positive" in the gauge's microamp units; the gauge reads
# 196-284 mA while charging (F0064), so 20 mA separates the two states.
CURRENT_UA=${CURRENT_UA:-20000}

# The paths are overridable so the unplug/replug revert can be exercised against
# a fake tree on the phone, where the real cable cannot be pulled over ssh.
GAUGE=${CHARGE_GAUGE:-/sys/class/power_supply/bq27541-0}
CTRL=${CHARGE_CTRL:-/sys/class/power_supply/qcom-battmgr-bat/charge_behaviour}
USB=${CHARGE_USB:-/sys/class/power_supply/qcom-battmgr-usb}
TARGET_FILE=${CHARGE_TARGET_FILE:-/run/nord4/charge-target}

log() {
	if [ -w /dev/kmsg ]; then
		printf '%s\n' "charge-ceiling: $*" > /dev/kmsg
	else
		printf '%s\n' "charge-ceiling: $*"
	fi
}

rd() {
	tr -d '\n' < "$1" 2>/dev/null
}

is_uint() {
	case "$1" in ''|*[!0-9]*) return 1 ;; esac
	return 0
}

is_int() {
	case "$1" in ''|*[!0-9-]*|*-*[!0-9]*) return 1 ;; esac
	return 0
}

gauge_ready() {
	[ -r "$GAUGE/capacity" ] && [ -r "$GAUGE/current_now" ] && [ -r "$GAUGE/temp" ]
}

read_gauge() {
	cap=$(rd "$GAUGE/capacity")
	cur=$(rd "$GAUGE/current_now")
	temp=$(rd "$GAUGE/temp")
}

# Plausibility: an implausible reading stops the test rather than driving a
# charge transition from it.
gauge_plausible() {
	is_uint "$cap" && [ "$cap" -le 100 ] || return 1
	is_int "$cur" && [ "$cur" -ge -20000000 ] && [ "$cur" -le 20000000 ] || return 1
	is_int "$temp" && [ "$temp" -ge -400 ] && [ "$temp" -le 1000 ] || return 1
	return 0
}

# The attribute prints the available behaviours with the current one in
# brackets ("auto [inhibit-charge]"), so the value is the bracketed token.
behaviour_now() {
	rd "$CTRL" | sed -n 's/.*\[\([^]]*\)\].*/\1/p'
}

# Write one value and verify the driver's cached state; the firmware's reply
# decides the cache, so a readback different from the request is a failure.
set_behaviour() {
	want=$1

	if [ "$(behaviour_now)" = "$want" ]; then
		return 0
	fi

	if printf '%s\n' "$want" > "$CTRL" 2>/dev/null; then
		got=$(behaviour_now)
		if [ "$got" = "$want" ]; then
			log "write $want: ok (readback $got, capacity=${cap:-?} current=${cur:-?} temp=${temp:-?})"
			return 0
		fi
		log "write $want: readback ${got:-absent}"
		return 1
	fi

	log "write $want: FAILED (errno $?)"
	return 1
}

# Confirm a transition from the gauge's current. A stop is current at or near
# zero; a resume is positive current. Both are checked for CONFIRM_S.
confirm() {
	what=$1
	deadline=$(( $(date +%s) + CONFIRM_S ))
	last=

	while [ "$(date +%s)" -lt "$deadline" ]; do
		sleep "$CONFIRM_STEP_S"
		[ -r "$GAUGE/current_now" ] || continue
		last=$(rd "$GAUGE/current_now")
		case "$what" in
		stopped)
			if is_int "$last" && [ "${last#-}" -le "$CURRENT_UA" ]; then
				log "confirm stop: current=${last} uA after ${CONFIRM_STEP_S}s"
				return 0
			fi
			;;
		charging)
			if is_int "$last" && [ "$last" -gt "$CURRENT_UA" ]; then
				log "confirm charge: current=${last} uA after ${CONFIRM_STEP_S}s"
				return 0
			fi
			;;
		esac
	done

	log "confirm $what: FAILED, current=${last:-absent} uA after ${CONFIRM_S}s"
	return 1
}

# The one-shot target, or empty. Only 50-100 is a target; anything else (a
# partial write, a typo, a value at or below the default ceiling) is ignored.
read_target() {
	[ -r "$TARGET_FILE" ] || return 0
	v=$(tr -d ' \n' < "$TARGET_FILE")
	is_uint "$v" && [ "$v" -ge 50 ] && [ "$v" -le 100 ] && printf '%s' "$v"
}

usb_online() {
	rd "$USB/online"
}

# The revert trigger. It runs between the 30 s policy samples so an unplug is
# seen within ~2 s. Only a plug observed before the unplug arms the revert: a
# target set while unplugged (about to go out) survives the first plug.
check_usb() {
	u=$(usb_online)
	[ -n "$u" ] || return 0
	if [ -n "$usb_prev" ] && [ "$usb_prev" != "$u" ]; then
		if [ "$usb_prev" = 1 ] && [ "$u" = 0 ] && [ -n "$last_target" ]; then
			unplug_seen=1
			log "USB charger unplugged with target ${last_target}%; the replug reverts to ${STOP_SOC}%/${RESUME_SOC}%"
		elif [ "$usb_prev" = 0 ] && [ "$u" = 1 ] && [ "$unplug_seen" = 1 ]; then
			unplug_seen=0
			rm -f "$TARGET_FILE"
			log "USB charger replugged: one-shot target ${last_target}% cleared, back to ${STOP_SOC}%/${RESUME_SOC}%"
			last_target=
			force_resume=0
		fi
	fi
	usb_prev=$u
}

# Sleep SAMPLE_S in short steps so check_usb sees an unplug near its edge.
nap() {
	n=$1
	step=2
	[ "$n" -lt "$step" ] && step=$n
	while [ "$n" -gt 0 ]; do
		check_usb
		sleep "$step"
		n=$((n - step))
	done
}

# stop | resume | hold, from one sample. Temperature outranks the SOC: a hot
# pack is inhibited even when it is below the resume point. STOP_EFF/RESUME_EFF
# are the policy in force: 45/40 by default, the one-shot target's while set.
verdict() {
	if [ "$temp" -gt $((TEMP_MAX_C * 10)) ]; then
		echo stop
		return
	fi
	if [ "$cap" -ge "$STOP_EFF" ]; then
		echo stop
		return
	fi
	if [ "$cap" -le "$RESUME_EFF" ]; then
		echo resume
		return
	fi
	echo hold
}

# The initramfs one shot (ADR-0009 point 4): a boot that starts full or hot
# must not charge while the rootfs comes up. Below the stop point, leave auto.
init_once() {
	if ! gauge_ready; then
		log "init: no gauge, SOC unknown; inhibiting charging"
		set_behaviour inhibit-charge
		return
	fi

	read_gauge
	if ! gauge_plausible; then
		log "init: implausible gauge sample capacity=$cap current=$cur temp=$temp; inhibiting charging"
		set_behaviour inhibit-charge
		return
	fi

	if [ "$cap" -ge "$STOP_SOC" ] || [ "$temp" -gt $((TEMP_MAX_C * 10)) ]; then
		set_behaviour inhibit-charge
		log "init: capacity=$cap temp=$temp at the stop point; charging inhibited"
	else
		log "init: capacity=$cap temp=$temp below the stop point; left auto"
	fi
}

run_loop() {
	if [ ! -e "$CTRL" ]; then
		log "no $CTRL: the kernel has no OPPO charge control"
		return 1
	fi

	log "supervisor start: stop=${STOP_SOC}% resume=${RESUME_SOC}% temp_max=${TEMP_MAX_C}C sample=${SAMPLE_S}s target=$TARGET_FILE"
	log "state=$(behaviour_now)"

	last_verdict=hold
	streak=0
	last_change=0
	last_target=
	unplug_seen=0
	usb_prev=
	force_resume=0
	check_usb

	while :; do
		if ! gauge_ready; then
			log "gauge absent, SOC unknown; inhibiting charging"
			set_behaviour inhibit-charge
			nap "$SAMPLE_S"
			continue
		fi

		read_gauge
		if ! gauge_plausible; then
			log "implausible sample capacity=$cap current=$cur temp=$temp; inhibiting charging"
			set_behaviour inhibit-charge
			nap "$SAMPLE_S"
			continue
		fi

		# The one-shot target (ADR-0026) changes the policy in force.
		target=$(read_target)
		if [ -n "$target" ] && [ "$target" != "$last_target" ]; then
			last_target=$target
			unplug_seen=0
			force_resume=1
			log "one-shot target ${target}%: stop at ${target}%, resume at $((target - 5))%"
		elif [ -z "$target" ] && [ -n "$last_target" ]; then
			log "one-shot target ${last_target}% cleared; back to ${STOP_SOC}%/${RESUME_SOC}%"
			last_target=
			unplug_seen=0
			force_resume=0
		fi
		STOP_EFF=$STOP_SOC
		RESUME_EFF=$RESUME_SOC
		if [ -n "$last_target" ]; then
			STOP_EFF=$last_target
			RESUME_EFF=$((last_target - 5))
		fi

		v=$(verdict)
		if [ "$v" = "$last_verdict" ]; then
			streak=$((streak + 1))
		else
			last_verdict=$v
			streak=1
		fi

		# Two consecutive samples with the same verdict, never closer than
		# MIN_TRANSITION_S to the previous transition.
		if [ "$streak" -ge 2 ]; then
			want=
			[ "$v" = stop ] && [ "$(behaviour_now)" != inhibit-charge ] && want=inhibit-charge
			[ "$v" = resume ] && [ "$(behaviour_now)" != auto ] && want=auto
			if [ -n "$want" ]; then
				now=$(date +%s)
				if [ $((now - last_change)) -lt "$MIN_TRANSITION_S" ]; then
					log "transition to $want deferred: $((now - last_change))s since the last one"
				elif set_behaviour "$want"; then
					last_change=$(date +%s)
					streak=0
					if [ "$want" = inhibit-charge ]; then
						confirm stopped
					else
						confirm charging
					fi
				fi
			fi
		fi

		# A target set on a pack held at the ceiling starts charging at once;
		# that is the owner's action, not a policy transition.
		if [ "$force_resume" = 1 ]; then
			if [ "$cap" -ge "$STOP_EFF" ] || [ "$(behaviour_now)" = auto ]; then
				force_resume=0
			elif set_behaviour auto; then
				last_change=$(date +%s)
				streak=0
				force_resume=0
				confirm charging
			fi
		fi

		nap "$SAMPLE_S"
	done
}

case "${1:-}" in
"--init") init_once ;;
"") run_loop ;;
*) printf 'usage: %s [--init]\n' "$0" >&2; exit 2 ;;
esac
