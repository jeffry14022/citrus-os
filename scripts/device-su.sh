#!/usr/bin/env bash
# Jalankan satu perintah sebagai root di HP, dengan pencarian biner `su` Magisk.
# Pemakaian: bash scripts/device-su.sh "<perintah>"
set -euo pipefail
source "$(dirname "$0")/lib.sh"

[ $# -ge 1 ] || die "Pemakaian: bash scripts/device-su.sh \"<perintah>\""
require_device
dev_su "$1"
