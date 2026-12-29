#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# setup-hy300.sh — Interactive end-to-end setup for the JMGO HY300 projector
#
# Modes:
#   ./setup-hy300.sh                 full interactive run
#   ./setup-hy300.sh --probe         show device info + all installed packages
#   ./setup-hy300.sh --debloat-only  skip launcher build/install
#   ./setup-hy300.sh --launcher-only skip debloat
#
# Prerequisites (once): run ./setup.sh to install the Python ADB client and SDK.
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail
cd "$(dirname "$0")"

export TV_HOST="${TV_HOST:-192.168.1.165}"
export DEVICE_SLUG="hy300"
export DEVICE_LABEL="JMGO HY300 projector"
export MODE="${1:-}"

# JMGO / Dangbei package prefix for the auto-detector in the core script.
# The core also auto-detects by ro.product.manufacturer, so this is a belt-and-braces.
export MFG_PKG_PREFIX="jmgo|dangbei|pptv|hpplay"

# Known stock launcher on JMGO HY300 firmware.
# The core will auto-detect if this guess is wrong (it checks all candidates).
export STOCK_LAUNCHER="com.jmgo.launcher/.MainActivity"

source tools/setup-tv-core.sh
