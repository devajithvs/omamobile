# OnePlus Nord 4 (avalon) — test-root facts the port carries

The S0/S1/S2 RAM-boot roots established these facts; the device package
carries the configuration that acts on them, and the firmware they need is
staged from the owner's own images (never shipped).

## Storage

- UFS `sda`: `userdata` is `sda14`; the NV/calibration/`super` partitions are
  the rest (F0744's table). `boot_b` is on a different LUN, `sde` (F0736), so
  the guard never sees it and fastboot writes it, not this filesystem.
- `omamobile-storage-guard.service` runs before udev/sysinit: it keeps the
  `userdata` disk writable and sets every other `sd*` device read-only
  (`blockdev --setro`). A refusal is logged and left as it was; boot continues.

## USB

- The test link is `usb0` at `172.16.43.1/24`
  (`/usr/lib/systemd/network/20-usb0.network`), reached from the host's
  `enx024e34000002` (`172.16.43.2/24`) with `ssh <device-user>@172.16.43.1`.
- The install-link gadget at `172.16.42.1/24` belongs to
  `omamobile-install-link`; only one of the two must claim the UDC at a time
  (F0751 §4).

## GPU and display

- `msm.separate_gpu_kms=1`: `card0` is the Adreno (render `renderD128`),
  `card1` is the KMS/DSI display. `eglinfo` reports freedreno `FD735`
  (Mesa 26.3.1 or newer; the no-speedbin record is upstream since 26.3.0).
- Sysfs: panel blank is `/sys/class/drm/card1-DSI-1/dpms` (`Off`/`On`);
  backlight is `/sys/class/backlight/ae94000.dsi.0`, 0–3999, writable by root.
  There is no `fb0` (`drm_kms_helper.fbdev_emulation=0`).
- The GPU's three firmware files are in `firmware/gpu-firmware.tsv`; without
  `gen71100_sqe.fw` and `gen71100_gmu.bin` every `GET_PARAM` is `-ENXIO`
  (F0752), which looks like a Mesa device-table failure but is not.

## Touch

- `event3` is the `Synaptics S3910 Touchscreen`; udev tags it `Touchscreen`,
  libinput sees `cap:t ntouches 10 calib`, and `evtest --query event3 EV_KEY
  BTN_TOUCH` succeeds. Node: `/dev/input/by-path/platform-a90000.spi-cs-0-event`.
- The `libinput` CLI is ALARM's separate `libinput-tools` package (the library
  package ships only `libinput.so`); `evtest` is its own package. Neither is a
  dependency of the shell.

## Wi-Fi and Bluetooth

- `ath11k` is built into the kernel and probes before the root is mounted, so
  its firmware is missing at the first probe. `omamobile-wifi-bind.service`
  binds `17110040.wifi` once the root has `qca6750/wpss.mdt`; the WCN6750
  board file is `ath11k/WCN6750/hw1.0/board-2.bin` (F0743/F0744).
- NetworkManager must not randomise the scan MAC: `wifi.scan-rand-mac-address
  =no` (`/usr/lib/NetworkManager/conf.d/10-nord4-scan.conf`). Credentials are
  the owner's and are never in the rootfs or this package.
- Bluetooth: `qca/msbtfw12.*` and `qca/msnv12*.bin` are in the S2 manifest;
  `hci0` comes up on the built-in UART (F0751).

## Audio, modem, sensors

- Card: `sm7675` / long name `OnePlus Nord 4`; the UCM is
  `/usr/share/alsa/ucm2/conf.d/sm7675/OnePlus Nord 4.conf` including
  `/Qualcomm/sm7675/HiFi.conf`, both in this package (they are ours, from
  `nord4_mainline`'s server rootfs). The topology `qcom/sm7675/OnePlus Nord
  4-tplg.bin`, `tfa98xx.cnt`, the ADSP (`adsp2.*`) and modem (`modem.*`)
  images are in the S2 firmware manifest.
- `remoteproc1` (ADSP) and `remoteproc0` (modem) boot from those images;
  QRTR/rmtfs/tqftpserv and the sensors stack are the port's next units
  (F0751).
