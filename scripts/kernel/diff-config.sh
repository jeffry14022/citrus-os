#!/usr/bin/env bash
# Bandingkan config kernel kita (/k/.config di container kbuilder) dengan
# config stok HP (build/kernel/device.config). Fokus: simbol yang BERUBAH
# nilai, karena di situlah penyebab boot hang paling mungkin berada.
#
#   bash scripts/kernel/diff-config.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
STOCK=build/kernel/device.config
[ -s "$STOCK" ] || { echo "config stok belum ada: $STOCK"; exit 1; }

norm() {
  awk '
    /^# CONFIG_[A-Z0-9_]+ is not set$/ { sub(/^# /, ""); sub(/ is not set$/, "=n"); print; next }
    /^CONFIG_[A-Z0-9_]+=/ { print }
  ' "$1" | sort
}
docker exec kbuilder cat /k/.config > build/kernel/ours.config || exit 1

norm "$STOCK" > /tmp/stock.norm
norm build/kernel/ours.config > /tmp/ours.norm

echo "== nilai berbeda (stok -> kita) =="
join -t= -j1 /tmp/stock.norm /tmp/ours.norm 2>/dev/null | awk -F= '$2!=$3 {printf "  %-52s %-8s -> %s\n", $1, $2, $3}'

echo
echo "== hanya ada di kita (stok tidak menyebut) =="
comm -13 <(cut -d= -f1 /tmp/stock.norm | sort) <(cut -d= -f1 /tmp/ours.norm | sort) | sed 's/^/  /'

echo
echo "== hanya ada di stok (kita tidak punya) =="
comm -23 <(cut -d= -f1 /tmp/stock.norm | sort) <(cut -d= -f1 /tmp/ours.norm | sort) | sed 's/^/  /'
