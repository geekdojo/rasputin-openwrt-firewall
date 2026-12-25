#!/usr/bin/env bash
#
# patch-imagebuilder-abi.sh — backport OpenWrt's fix for the ImageBuilder's
# ABI-suffix parse into a 25.12.6 ImageBuilder Makefile.
#
# Usage: patch-imagebuilder-abi.sh <imagebuilder/Makefile>
#
# WHY. The 25.12.6 ImageBuilder appends each package's ABI version to its name
# (GetABISuffix) by reading `apk query --fields tags` with
#   grep openwrt:abiversion | awk -F= '{print $2; exit}'
# That assumes one tag per line. apk prints all of a package's tags on ONE line,
# so once a package carries a second tag, the suffix swallows it: tags
# "openwrt:abiversion=2 openwrt:section=libs" give the suffix
# "2 openwrt:section", and `apk add` then asks for a package literally named
# "openwrt:section":
#   ERROR: unable to select packages:
#     openwrt:section (no such package):
#       required by: world[openwrt:section]
# The 25.12 package feeds were rebuilt on 2026-12-16 (packages.adb
# Last-Modified 09:29 UTC) with openwrt:section tags, so every build from then
# failed this way (firewall release run 49996521432, 2026-12-17), although the
# canary of 2026-12-15 had built fine against the previous feed.
#
# THE FIX is upstream's, byte for byte: openwrt/openwrt 2781973f on the
# openwrt-25.12 branch (2026-12-13, cherry-pick of 5f889eaa, PR #21660,
# "imagebuilder: fix parsing ABI for apk packages"). v25.12.7 is the first
# tagged release with it: its ImageBuilder Makefile already carries the fixed
# line, and this script changes nothing there.
#
# Idempotent. Fails closed: if the Makefile holds neither the known-broken line
# nor the fixed one, it stops, because an unknown GetABISuffix is not ours to
# guess at.
set -euo pipefail

mk="${1:?usage: patch-imagebuilder-abi.sh <imagebuilder/Makefile>}"
[ -f "$mk" ] || { echo "ERROR: $mk does not exist" >&2; exit 1; }

# The two lines, exactly as they appear in the Makefile. Single-quoted pieces so
# nothing is expanded; the $$ is make's escape for a literal $.
q="'"
broken='$(shell $(APK) query --fields tags --match provides $(1) | grep openwrt:abiversion | awk -F= '"${q}"'{print $$2; exit}'"${q}"')'
fixed='$(shell $(APK) query --fields tags --match provides $(1) | tr '"${q} ${q} ${q}"'\n'"${q}"' | grep '"${q}"'^openwrt:abiversion='"${q}"' | cut -d= -f2)'

if grep -qxF -- "$fixed" "$mk"; then
	echo "  ImageBuilder ABI parse: already fixed"
	exit 0
fi
if ! grep -qxF -- "$broken" "$mk"; then
	echo "ERROR: $mk has neither the known-broken nor the fixed GetABISuffix line;" >&2
	echo "  re-read the ImageBuilder's GetABISuffix before building." >&2
	grep -n -A2 'define GetABISuffix' "$mk" >&2 || true
	exit 1
fi
n=$(grep -cxF -- "$broken" "$mk")
[ "$n" = 1 ] || { echo "ERROR: $mk has $n copies of the broken GetABISuffix line, expected 1" >&2; exit 1; }

tmp="$mk.rasputin-abi.$$"
BROKEN="$broken" FIXED="$fixed" awk '
	$0 == ENVIRON["BROKEN"] { print ENVIRON["FIXED"]; next }
	{ print }
' "$mk" > "$tmp"
grep -qxF -- "$fixed" "$tmp" || { rm -f "$tmp"; echo "ERROR: the patched Makefile lacks the fixed line" >&2; exit 1; }
mv "$tmp" "$mk"
echo "  ImageBuilder ABI parse: patched (openwrt/openwrt 2781973f)"
