# avalon GPU record (S1, Entry 91)

The Nord 4's Adreno 735 renders on freedreno through ALARM's `mesa`
(`1:26.3.1-3`): `eglinfo -B -p surfaceless` reports `OpenGL core profile
renderer: FD735`, `4.6 (Core Profile) Mesa 26.3.1-arch1.3`, ES 3.2, and
Hyprland's aquamarine creates `CDRMRenderer` on `/dev/dri/renderD128` with
`Vendor: freedreno`, `Renderer: FD735`. Evidence: `nord4_mainline`
`results/omamobile/2026-12-12-s1gpu/` and F0752.

Two things make that work, and neither is this package's mesa:

1. **Mesa >= 26.3.0.** The Avalon DTB has no `speed_bin` nvmem cell, so
   `MSM_PARAM_CHIP_ID` reads `0xffff43030B00`; mesa's FD735 row is the
   no-speedbin `GPUId(chip_id=0xffff43030B00)`, added upstream in 26.3.0
   (`9c82a78f18d`). Older mesa needs the record patched in. The Pixel
   `packages/mesa` is panfrost-only and has no `msm_dri.so`; do not use it for
   avalon.
2. **The three OTA firmware files**, staged from the owner's own image and
   never shipped: `qcom/gen71100_sqe.fw`, `qcom/gen71100_gmu.bin` and
   `qcom/lamma/gen71100_zap.mbn`. Their digests and destinations are in
   `packages/omamobile-device-avalon/firmware/gpu-firmware.tsv`. Without the
   first two the kernel logs `adreno_request_fw` failures, the msm GPU is not
   initialized, and freedreno's `get_param` returns `-6 ENXIO` — the error that
   looks like a missing device record but is not.

The panel is `1240x2772@120` and the session's `systemctl --failed` is empty on
this renderer. Vulkan needs `vulkan-freedreno` from ALARM; S1's gate is
EGL/Gallium only. Frame intervals and touch are the next unit of Entry 91.
