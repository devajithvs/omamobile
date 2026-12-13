#!/bin/sh
# /usr/local/sbin/nord4-gpu-opp.sh — cap the Adreno's devfreq at the top OPP this
# rail actually reaches (F0152).
#
# palawan.dtsi's gpu_opp_table carries eleven levels, the top two being 1000000000 Hz
# at RPMH_REGULATOR_LEVEL_TURBO_L1 and 1100000000 Hz at TURBO_L2. This SoC's GX rail
# has no such corners — the vendor's own table for the same chip ends at 950000000 Hz
# at TURBO_L0 — and at either of the two the GPU does not speed up, it drops to the
# crystal: the CP's cycle counter reads 19 MHz there but 950 MHz at the TURBO_L0
# level, and an fp32 FMA loop falls from ~250 GFLOPS to 7. The simple_ondemand
# governor picks the top OPP whenever the GPU is busy, so every load lands in that
# state: llama.cpp's Vulkan backend ran 19–31x slower than the CPU and each submit
# outlasted the driver's ~1 s hangcheck, which then declared a lockup and the Vulkan
# device was lost (F0145, F0147, F0152).
#
# Until a kernel image carries results/gpu/2026-11-15-membench/
# 0001-arm64-dts-qcom-palawan-drop-the-two-GPU-OPPs-this-ra.patch (which removes the
# two levels), cap the OPP here. The cap is harmless after that patch lands: 950 MHz
# is then simply the maximum, and this script writes it and succeeds.
#
# Run by nord4-gpu-opp.service. Idempotent; a bounded retry covers a boot where the
# GPU has not probed far enough to have published its devfreq device yet.

export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

DEV=/sys/class/devfreq/3d00000.gpu
MAX=950000000

log() {
	printf '%s\n' "nord4: gpu-opp: $*" > /dev/kmsg 2>/dev/null
	printf '%s\n' "nord4: gpu-opp: $*"
}

# 1. The devfreq device msm registers for the GPU. 30 s is the same order as the
# other boot units wait for their hardware.
waited=0
while [ ! -w "$DEV/max_freq" ]; do
	if [ "$waited" -ge 30 ]; then
		log "$DEV/max_freq is absent or read-only after ${waited}s"
		exit 1
	fi
	sleep 1
	waited=$((waited + 1))
done

before=$(cat "$DEV/max_freq" 2>/dev/null)
printf '%s\n' "$MAX" > "$DEV/max_freq" || {
	log "writing $MAX to $DEV/max_freq failed"
	exit 1
}

after=$(cat "$DEV/max_freq" 2>/dev/null)
if [ "$after" != "$MAX" ]; then
	log "$DEV/max_freq reads ${after:-unreadable} after writing $MAX"
	exit 1
fi

log "$DEV/max_freq ${before:-unreadable} -> $after (cur $(cat "$DEV/cur_freq" 2>/dev/null), governor $(cat "$DEV/governor" 2>/dev/null))"
exit 0
