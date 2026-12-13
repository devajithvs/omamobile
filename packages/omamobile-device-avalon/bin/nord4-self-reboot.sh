#!/bin/sh
# /usr/local/sbin/nord4-self-reboot.sh — the unattended image ends itself.
#
# Standing order: every agent-run boot returns the phone to stock Android by itself.
# The delay is /etc/nord4/auto-reboot-seconds (the image build sets it, default 150);
# deleting that file is how the owner approves a long run (owner decision 5: only
# after the charge ceiling is proven). `reboot -f` is the same call the Alpine
# bring-up root used, and it does not depend on a clean shutdown on a RAM root.
#
# Run by nord4-self-reboot.service.

export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

log() {
	printf '%s\n' "nord4: self-reboot: $*" > /dev/kmsg 2>/dev/null
	printf '%s\n' "nord4: self-reboot: $*"
}

FILE=/etc/nord4/auto-reboot-seconds
if [ ! -s "$FILE" ]; then
	log "no $FILE: this image does not self-reboot (owner-approved long run)"
	exit 0
fi
S=$(cat "$FILE")
case "$S" in
	''|*[!0-9]*) log "$FILE is not a number of seconds: '$S'; not rebooting"; exit 1 ;;
esac
if [ "$S" -lt 30 ] || [ "$S" -gt 86400 ]; then
	log "$FILE=$S is outside 30..86400; not rebooting"
	exit 1
fi

log "rebooting in ${S}s (remove $FILE for an owner-approved long run)"
sleep "$S"
log "reboot after ${S}s"
sync
exec /sbin/reboot -f
