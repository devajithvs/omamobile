#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Assemble the phone's own WCN6750 board-2.bin from the modem partition.

The image ships no firmware. linux-firmware's generic container (`a1583695…`)
makes this unit's 5 GHz receive silent (F0162): the firmware reports
`board_id 0xff` and needs the phone's own region blob inside the ath11k
container. This rewrites the installed container's two IEs for
`bus=ahb,qmi-chip-id=1,qmi-board-id=255`:

  - the BOARD IE becomes `bdwlan.e0f`'s ELF wrapper with `bdwlan.b0a`'s bytes
    in `.data` (the shape ath11k hands the firmware through QMI; the vendor
    region mapping picks b0a for a US/unknown operator);
  - the REGDB IE becomes the phone's `regdb.bin`.

The input container supplies the IE framing only; the result is the daily's
`6e821c6d…` file that joined 5220 MHz (F0162, F0187). Nothing is fetched and
nothing is written outside OUTPUT.

Usage: nord4-board-2.py TEMPLATE ELF REGION REGDB OUTPUT
"""
import hashlib
import struct
import sys

NAME = b"bus=ahb,qmi-chip-id=1,qmi-board-id=255"
MAGIC = b"QCA-ATH11K-BOARD\x00"  # 17 B, padded to 20 (ath11k core.c:1702-1803)


def al4(n):
    return (n + 3) & ~3


def ie(ie_id, payload):
    return struct.pack("<II", ie_id, len(payload)) + payload + b"\x00" * (al4(len(payload)) - len(payload))


def board_ies(buf):
    """Yield (outer_ie_id, inner_name, inner_blob) for every board-2 IE."""
    assert buf[:len(MAGIC)] == MAGIC, buf[:20]
    off = al4(len(MAGIC))
    while off + 8 <= len(buf):
        ie_id, ie_len = struct.unpack_from("<II", buf, off)
        body = buf[off + 8:off + 8 + ie_len]
        p, name, blob = 0, b"", b""
        while p + 8 <= len(body):
            i2, l2 = struct.unpack_from("<II", body, p)
            if i2 == 0:
                name = body[p + 8:p + 8 + l2]
            elif i2 == 1:
                blob = body[p + 8:p + 8 + l2]
            p += 8 + al4(l2)
        yield ie_id, name, blob
        off += 8 + al4(ie_len)


def wrap_elf(template, data):
    """The template's .data section replaced by `data`; the sizes must agree."""
    shoff, = struct.unpack_from("<I", template, 32)
    shentsize, = struct.unpack_from("<H", template, 46)
    shnum, = struct.unpack_from("<H", template, 48)
    for i in range(shnum):
        o = shoff + i * shentsize
        _n, typ, _f, _a, off, size = struct.unpack_from("<IIIIII", template, o)
        if typ == 1:  # SHT_PROGBITS == .data
            if len(data) != size:
                raise SystemExit("nord4-board-2: region blob is %d B, %s .data is %d B"
                                 % (len(data), "the wrapper's", size))
            return template[:off] + data + template[off + size:]
    raise SystemExit("nord4-board-2: no .data section in the ELF wrapper")


def lookup(buf, name=NAME):
    for ie_id, n, blob in board_ies(buf):
        if ie_id == 0 and n == name:
            return blob
    return None


def main():
    if len(sys.argv) != 6:
        raise SystemExit("usage: nord4-board-2.py TEMPLATE ELF REGION REGDB OUTPUT")
    template_path, elf_path, region_path, regdb_path, out_path = sys.argv[1:]
    template = open(template_path, "rb").read()
    wrapper = open(elf_path, "rb").read()
    region = open(region_path, "rb").read()
    regdb = open(regdb_path, "rb").read()
    blob = wrap_elf(wrapper, region)

    out = bytearray(MAGIC + b"\x00" * (al4(len(MAGIC)) - len(MAGIC)))
    nboard = nregdb = 0
    for ie_id, name, old_blob in board_ies(template):
        payload = old_blob
        if ie_id == 0 and name == NAME:
            payload, nboard = blob, nboard + 1
        elif ie_id == 1 and name == NAME:
            payload, nregdb = regdb, nregdb + 1
        out += ie(ie_id, ie(0, name) + ie(1, payload))
    if nboard != 1 or nregdb != 1:
        raise SystemExit("nord4-board-2: template has %d BOARD and %d REGDB IEs for %s"
                         % (nboard, nregdb, NAME.decode()))
    if lookup(out) != blob:
        raise SystemExit("nord4-board-2: the container does not return the blob it was built with")

    with open(out_path, "wb") as f:
        f.write(out)
    print("region %d B sha256 %s" % (len(region), hashlib.sha256(region).hexdigest()))
    print("wrote %s: %d B sha256 %s" % (out_path, len(out), hashlib.sha256(out).hexdigest()))


if __name__ == "__main__":
    main()
