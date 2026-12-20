#!/bin/sh
# Stage the last Quartus build as a dated release, gated on timing closure.
#
#   ./release.sh             -> releases/NeXT-Color_YYYYMMDD.rbf (or the next
#                               free letter suffix for today: a, b, c, ...)
#   ./release.sh bender-beta -> releases/NeXT-Color-bender-beta_YYYYMMDD.rbf
set -eu
cd "$(dirname "$0")"

RBF=output_files/NeXT-Color.rbf
SOF=output_files/NeXT-Color.sof

[ -f "$RBF" ] || { echo "*** no $RBF: run quartus_sh --flow compile NeXT-Color first"; exit 1; }

if [ "$(stat -c %Y "$RBF")" -gt "$(stat -c %Y output_files/NeXT-Color.sta.summary)" ]; then
	echo "*** $RBF is newer than the timing summary: its timing is unverified, re-run STA"
	exit 1
fi

echo "== timing gate =="
scripts/check_timing.sh || { echo; echo "*** release REFUSED: timing not closed"; exit 1; }

day=$(date +%Y%m%d)
if [ $# -ge 1 ]; then
	out="releases/NeXT-Color-$1_${day}.rbf"
else
	out="releases/NeXT-Color_${day}.rbf"
	[ -e "$out" ] && for s in a b c d e f g h i j k l m n o p q r s t u v w x y z; do
		out="releases/NeXT-Color_${day}${s}.rbf"; [ -e "$out" ] || break
	done
fi
[ -e "$out" ] && { echo "*** $out already exists"; exit 1; }

cp "$RBF" "$out"
echo
echo "staged $out  ($(stat -c %s "$out") bytes, from $(date -r "$SOF" '+%Y-%m-%d %H:%M'))"
