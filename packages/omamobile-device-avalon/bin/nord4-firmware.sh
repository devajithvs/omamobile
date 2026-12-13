#!/bin/sh
# /usr/local/sbin/nord4-firmware.sh — stage the blobs the kernel loads, from the phone itself.
#
# The image carries no firmware (ADR-0022 point 7, Entry 73): every blob comes from
#   - the phone's modem partition (vfat, read-only): the ADSP, CDSP, modem and IPA images,
#     the WPSS bundle (qca6750/wpss.*), the modem's mcfg/so tree and its QDB (F0039, F0040);
#   - the phone's modem partition, qca6750: the WCN6750 board data (bdwlan.e0f wrapper,
#     bdwlan.b0a region blob and regdb.bin), which nord4-board-2.py assembles into
#     board-2.bin inside the installed generic container (F0162, F0187);
#   - the phone's bluetooth partition (vfat, read-only): the BT patch files under image/
#     (msbtfw12.*, msnv12.bin), copied to /lib/firmware/qca/ where btqca asks for them (F0140);
#   - the flash-time layer at /usr/lib/firmware: the blobs no readable partition holds
#     (the Adreno qcom/ tree, the amp calibration), applied by image/tools/apply-layer.sh
#     outside the image hash.
# Nothing is committed, copied into the image or sent anywhere.
#
# Mounting any UFS filesystem is owner-gated (standing orders 2026-11-14): the partition
# half runs only when /etc/nord4/firmware-mounts-ok exists. nord4-firstboot.sh writes that
# file after the owner approves the read-only mount on the phone; without it this unit only
# logs that no source was approved.
#
# Run by nord4-firmware.service, before udev's coldplug, so the ath11k_pci, btqca and msm
# modules find their blobs. Dry run: NORD4_FIRMWARE_DRY_RUN=1 sh nord4-firmware.sh

export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

log() {
	{ printf '%s\n' "nord4: firmware: $*" > /dev/kmsg; } 2>/dev/null
	printf '%s\n' "nord4: firmware: $*"
}

DEST=/lib/firmware
APPROVAL=/etc/nord4/firmware-mounts-ok
DRY=${NORD4_FIRMWARE_DRY_RUN:-0}
SLOT_FILE=${NORD4_FIRMWARE_SLOT_FILE:-/proc/cmdline}

run() {
	if [ "$DRY" = 1 ]; then
		log "would: $*"
		return 0
	fi
	"$@"
}

slot_suffix() {
	s=$(tr ' ' '\n' < "$SLOT_FILE" 2>/dev/null | sed -n 's/^androidboot\.slot_suffix=//p' | head -n1)
	printf '%s\n' "${s:-_a}"
}

# The unit runs before udev, so /dev/disk/by-partlabel may not exist yet; the kernel's
# sysfs uevent has the label. Prefer the udev link when it is there.
partdev() { # LABEL
	label=$1
	if [ -e "/dev/disk/by-partlabel/$label" ]; then
		printf '/dev/disk/by-partlabel/%s\n' "$label"
		return 0
	fi
	for d in /sys/class/block/*; do
		[ -r "$d/uevent" ] || continue
		name=$(sed -n 's/^PARTNAME=//p' "$d/uevent" | head -n1)
		[ "$name" = "$label" ] && { printf '/dev/%s\n' "${d##*/}"; return 0; }
	done
	return 1
}

# True when the destination already has the file at the same size; a second boot copies nothing.
current() {
	[ -f "$DEST/$1" ] && [ "$(wc -c < "$DEST/$1")" = "$(wc -c < "$2")" ]
}

copy_one() { # SRC TARGET
	current "$2" "$1" && return 0
	case $2 in
	*/*) run mkdir -p "$DEST/${2%/*}" 2>/dev/null || true ;;
	esac
	run cp -f "$1" "$DEST/$2" || { log "copy $2 failed"; return 1; }
}

# Copy the top-level modem-partition files the kernel and the modem stack ask for by name.
copy_modem_tree() {
	mnt=$1
	[ -d "$mnt/image" ] || { log "$mnt: no image directory"; return 0; }
	n=0
	for f in "$mnt"/image/*; do
		[ -f "$f" ] || continue
		name=${f##*/}
		case $name in
		adsp2*|adsp2_dtb*|cdsp*|cdsp_dtb*|modem*|ipa_fws*|fw_ipa*|adspr.jsn|adsps.jsn|adspua.jsn|battmgr.jsn|modemr.jsn|cdspr.jsn)
			current "$name" "$f" || { copy_one "$f" "$name" && n=$((n + 1)); } ;;
		esac
	done
	# The WPSS bundle ath11k's PCI driver boots through the wpss remoteproc.
	if [ -d "$mnt/image/qca6750" ]; then
		for f in "$mnt"/image/qca6750/wpss.*; do
			[ -f "$f" ] || continue
			name=${f##*/}
			current "qca6750/$name" "$f" || { copy_one "$f" "qca6750/$name" && n=$((n + 1)); }
		done
		build_board "$mnt/image/qca6750"
	fi
	# The modem's service tree: so/ is the short-name set tqftpserv serves; mcfg is the
	# carrier configuration the modem reads on every attach. Both are large, so the
	# first boot copies each file once and later boots skip identical sizes.
	for d in modem_pr/so modem_pr/mcfg palawan; do
		[ -d "$mnt/image/$d" ] || continue
		find "$mnt/image/$d" -type f | while IFS= read -r f; do
			rel=${f#"$mnt/image/$d/"}
			current "$d/$rel" "$f" || copy_one "$f" "$d/$rel"
		done
	done
	log "modem: $n new file(s) staged; mcfg/so/palawan checked"
}

copy_bluetooth_tree() {
	mnt=$1
	[ -d "$mnt/image" ] || { log "$mnt: no image directory"; return 0; }
	n=0
	for f in "$mnt"/image/ms* "$mnt"/image/qca/*; do
		[ -f "$f" ] || continue
		name=${f##*/}
		current "qca/$name" "$f" || { copy_one "$f" "qca/$name" && n=$((n + 1)); }
	done
	log "bluetooth: $n new file(s) staged in qca/"
}

# The generic board-2.bin an image ships hears no 5 GHz on this unit: the firmware
# reports board_id 0xff and needs the phone's own region blob and regdb inside the
# ath11k container (F0162). Assemble it from the read-only modem partition; the
# installed file supplies only the container's IE framing. A missing input leaves
# the generic file in place, so 2.4 GHz Wi-Fi still starts.
build_board() { # QCA6750_DIR
	src=$1
	builder=/usr/bin/nord4-board-2.py
	elf=$src/bdwlan.e0f
	raw=$src/bdwlan.b0a
	regdb=$src/regdb.bin
	for f in "$builder" "$elf" "$raw" "$regdb"; do
		[ -e "$f" ] || { log "board: $f missing; the generic board file stays"; return 0; }
	done
	board=$DEST/ath11k/WCN6750/hw1.0/board-2.bin
	[ -f "$board" ] || { log "board: no installed container at $board; generic stays"; return 0; }
	out=/run/nord4-board-2.bin
	run python3 -I "$builder" "$board" "$elf" "$raw" "$regdb" "$out" 2>/dev/null ||
		{ log "board: assembly failed; the generic board file stays"; run rm -f "$out"; return 1; }
	if cmp -s "$out" "$board"; then
		log "board: the phone's own container is already installed"
	else
		run cp -f "$out" "$board" || { log "board: install failed; generic stays"; run rm -f "$out"; return 1; }
		log "board: installed the phone's own container ($(sha256sum "$board" | cut -c1-12))"
	fi
	run rm -f "$out"
}

MOUNT_POINT=
mount_ro() { # PART LABEL
	part=$1
	mnt=/mnt/firmware-$2
	MOUNT_POINT=
	[ -b "$part" ] || { log "$part: no block device"; return 1; }
	run mkdir -p "$mnt"
	run mount -o ro -t vfat "$part" "$mnt" || { log "$part: read-only mount failed"; return 1; }
	MOUNT_POINT=$mnt
}

# The WCN6750 AHB driver is built in (CONFIG_ATH11K=y), so it probes from the
# initramfs kernel before any root is mounted and qca6750/wpss.mdt is not found.
# Binding the platform device again after the WPSS bundle is staged in the root
# makes the probe succeed and wlan0 appears (F0564, F0570, F0589).
bind_wifi() {
	drv=/sys/bus/platform/drivers/ath11k
	[ -d "$drv" ] || return 0
	[ -e "$drv/17110040.wifi" ] && { log "wifi: 17110040.wifi already bound"; return 0; }
	if run sh -c "echo 17110040.wifi > $drv/bind" 2>/dev/null; then
		log "wifi: bound 17110040.wifi after staging the WPSS bundle"
	else
		log "wifi: could not bind 17110040.wifi"
	fi
}

main() {
	mkdir -p "$DEST" 2>/dev/null || true
	if [ -d /run/nord4/firmware ]; then
		n=$(find /run/nord4/firmware -type f | wc -l)
		run cp -a /run/nord4/firmware/. "$DEST"/ && log "injected: $n file(s) from /run/nord4/firmware"
	fi
	if [ ! -e "$APPROVAL" ]; then
		if [ "$DRY" = 1 ]; then
			log "plan: approval absent; with $APPROVAL would mount modem$slot and bluetooth$slot read-only"
			log "plan: modem$slot image/{qca6750/wpss.*,bdwlan.e0f,bdwlan.b0a,regdb.bin,adsp2*,cdsp*,modem*,ipa_fws*,*.jsn} -> $DEST"
			log "plan: modem$slot image/{modem_pr/so,modem_pr/mcfg,palawan} -> $DEST"
			log "plan: bluetooth$slot image/ms* -> $DEST/qca/"
			exit 0
		fi
		log "no UFS source approved ($APPROVAL absent); nothing mounted, UFS stays read-only"
		return 0
	fi
	slot=$(slot_suffix)
	mpart=$(partdev "modem$slot") || { log "modem$slot: no block device"; mpart=; }
	if [ -n "$mpart" ] && mount_ro "$mpart" modem; then
		copy_modem_tree "$MOUNT_POINT"
		run umount "$MOUNT_POINT"
	fi
	bpart=$(partdev "bluetooth$slot") || { log "bluetooth$slot: no block device"; bpart=; }
	if [ -n "$bpart" ] && mount_ro "$bpart" bluetooth; then
		copy_bluetooth_tree "$MOUNT_POINT"
		run umount "$MOUNT_POINT"
	fi
	bind_wifi
	log "done (slot $slot, dry run $DRY)"
}

main
