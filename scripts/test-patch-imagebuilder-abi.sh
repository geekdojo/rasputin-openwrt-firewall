#!/usr/bin/env bash
#
# test-patch-imagebuilder-abi.sh — tests for scripts/patch-imagebuilder-abi.sh.
#
# The fixtures carry the GetABISuffix block exactly as OpenWrt v25.12.6 ships it
# (broken) and as openwrt-25.12 carries it after 2781973f (fixed). Besides the
# file edits, the tests run each line's shell pipeline on the tags apk prints
# for a package that has two tags, so the behaviour the patch exists for is
# checked, not only the text. No network.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
patch="$here/patch-imagebuilder-abi.sh"
w="$(mktemp -d)"
trap 'rm -rf -- "$w"' EXIT
fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }

q="'"
broken='$(shell $(APK) query --fields tags --match provides $(1) | grep openwrt:abiversion | awk -F= '"${q}"'{print $$2; exit}'"${q}"')'
fixed='$(shell $(APK) query --fields tags --match provides $(1) | tr '"${q} ${q} ${q}"'\n'"${q}"' | grep '"${q}"'^openwrt:abiversion='"${q}"' | cut -d= -f2)'

mkfixture() { # <file> <GetABISuffix body line>
	{
		printf '%s\n' '# Get ABI version suffix for a package from an apk index' '#' '# 1: package name'
		printf '%s\n' 'define GetABISuffix'
		printf '%s\n' "$2"
		printf '%s\n' 'endef' '' 'PACKAGES:='
	} > "$1"
}

# run_line <Makefile line> <tags apk prints>: the line's pipeline, as make would
# run it ($$ -> $), fed the tags.
run_line() {
	pipe=${1#*'$(1) | '}
	pipe=${pipe%')'}
	pipe=$(printf '%s' "$pipe" | sed 's/\$\$/$/g')
	printf '%s\n' "$2" | sh -c "$pipe"
}

two_tags='openwrt:abiversion=2 openwrt:section=libs'

# 1. The bug, reproduced on the broken line.
got=$(run_line "$broken" "$two_tags")
[ "$got" = "2 openwrt:section" ] && ok "broken line turns two tags into the suffix '2 openwrt:section'" \
	|| bad "broken line gave '$got', expected '2 openwrt:section'"

# 2. The fixed line gives the ABI version alone, with one tag or two.
got=$(run_line "$fixed" "$two_tags")
[ "$got" = "2" ] && ok "fixed line gives '2' for two tags" || bad "fixed line gave '$got' for two tags"
got=$(run_line "$fixed" 'openwrt:abiversion=20260213')
[ "$got" = "20260213" ] && ok "fixed line gives the version for one tag" || bad "fixed line gave '$got' for one tag"
got=$(run_line "$fixed" 'openwrt:section=luci openwrt:cpe=cpe:/a:x:y')
[ -z "$got" ] && ok "fixed line gives no suffix when there is no abiversion tag" || bad "fixed line gave '$got' with no abiversion tag"

# 3. A broken Makefile is patched to exactly the fixed line, and nothing else changes.
mkfixture "$w/b.mk" "$broken"; mkfixture "$w/b.want" "$fixed"
if "$patch" "$w/b.mk" >/dev/null && cmp -s "$w/b.mk" "$w/b.want"; then ok "broken Makefile patched to the fixed line, rest unchanged"
else bad "broken Makefile not patched as expected"; diff "$w/b.want" "$w/b.mk" || true; fi

# 4. Idempotent.
cp "$w/b.mk" "$w/b.again"
if "$patch" "$w/b.mk" >/dev/null && cmp -s "$w/b.mk" "$w/b.again"; then ok "second run changes nothing"
else bad "second run changed the Makefile"; fi

# 5. An already-fixed Makefile (25.12.7+) is left alone.
mkfixture "$w/f.mk" "$fixed"; cp "$w/f.mk" "$w/f.orig"
out=$("$patch" "$w/f.mk")
if cmp -s "$w/f.mk" "$w/f.orig" && printf '%s' "$out" | grep -q 'already fixed'; then ok "already-fixed Makefile left alone"
else bad "already-fixed Makefile was changed or not reported"; fi

# 6. An unknown GetABISuffix fails closed and is not touched.
mkfixture "$w/u.mk" '$(shell $(APK) query --fields tags $(1) | something-else)'; cp "$w/u.mk" "$w/u.orig"
if "$patch" "$w/u.mk" >/dev/null 2>&1; then bad "unknown GetABISuffix accepted"
else cmp -s "$w/u.mk" "$w/u.orig" && ok "unknown GetABISuffix refused, file untouched" || bad "unknown GetABISuffix refused but file changed"; fi

# 7. Two copies of the broken line fail closed.
mkfixture "$w/d.mk" "$broken"; printf '%s\n' "$broken" >> "$w/d.mk"; cp "$w/d.mk" "$w/d.orig"
if "$patch" "$w/d.mk" >/dev/null 2>&1; then bad "two broken lines accepted"
else cmp -s "$w/d.mk" "$w/d.orig" && ok "two broken lines refused, file untouched" || bad "two broken lines refused but file changed"; fi

# 8. A missing Makefile fails.
if "$patch" "$w/missing.mk" >/dev/null 2>&1; then bad "missing Makefile accepted"; else ok "missing Makefile refused"; fi

# 9. The patched line's pipeline, read back from the patched file, behaves.
line=$(grep -A1 '^define GetABISuffix$' "$w/b.mk" | sed -n 2p)
got=$(run_line "$line" "$two_tags")
[ "$got" = "2" ] && ok "patched file's line gives '2' for two tags" || bad "patched file's line gave '$got'"

echo
if [ "$fail" = 0 ]; then echo "OK — patch-imagebuilder-abi.sh fixes the two-tag ABI parse and refuses what it does not know."
else echo "FAILED"; exit 1; fi
