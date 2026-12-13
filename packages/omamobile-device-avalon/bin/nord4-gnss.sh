#!/bin/sh
# /usr/local/sbin/nord4-gnss.sh -- run the GNSS client under the patched libqmi.
#
# The client (scripts/modem/nord4-gnss.c) needs libqmi's Register Master Client
# and the three Register Events TLVs, which 1.35.2 does not generate; the
# patched build is F0541's tree plus F0544's JSON hunk, 1.35.2 ABI
# (libqmi-glib.so.5.10.0, sha256 in provision/overlay.sha256). Only this unit's
# environment sees it, so the distro qmicli keeps its own library.
LD_LIBRARY_PATH=/usr/lib/nord4${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
export LD_LIBRARY_PATH
exec /usr/lib/nord4/nord4-gnss --state-dir /run/nord4-gnss \
	--pty-link /run/nord4-gnss/nmea "$@"
