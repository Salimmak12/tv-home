#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# setup-dq10.sh — Interactive end-to-end setup for the DQ10 Android TV
#
# Modes:
#   ./setup-dq10.sh                 full interactive run
#   ./setup-dq10.sh --probe         show device info + all installed packages
#   ./setup-dq10.sh --debloat-only  skip launcher build/install
#   ./setup-dq10.sh --launcher-only skip debloat
#
# Prerequisites (once): run ./setup.sh to install the Python ADB client and SDK.
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail
cd "$(dirname "$0")"

export TV_HOST="${TV_HOST:-192.168.1.112}"
export DEVICE_SLUG="dq10"
export DEVICE_LABEL="DQ10 Android TV"
export MODE="${1:-}"
export MFG_PKG_PREFIX=""   # auto-detected from ro.product.manufacturer
export STOCK_LAUNCHER=""    # auto-detected by the core script

source tools/setup-tv-core.sh
