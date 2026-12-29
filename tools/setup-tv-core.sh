#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# tools/setup-tv-core.sh — shared engine for setup-*.sh device scripts
#
# Callers must export before sourcing this file:
#   TV_HOST        e.g. 192.168.1.165
#   DEVICE_SLUG    e.g. hy300   (used for paths: examples/$DEVICE_SLUG/…)
#   DEVICE_LABEL   e.g. "JMGO HY300 projector"
#   MODE           $1 from the caller ("" | --probe | --debloat-only | --launcher-only)
#
# Optional exports (detected if absent):
#   STOCK_LAUNCHER  full component, e.g. com.google.android.apps.tv.launcherx/.home.HomeActivity
#   MFG_PKG_PREFIX  additional grep pattern for manufacturer packages, e.g. "com\.jmgo"
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

PY="tools/venv/bin/python"
DEBLOAT_LIST="examples/${DEVICE_SLUG}/debloat.txt"
RESTORE_SCRIPT="examples/${DEVICE_SLUG}/restore.sh"
SHOTS_DIR="examples/${DEVICE_SLUG}/screenshots"

RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'
info()    { echo -e "${CYAN}▶ $*${NC}"; }
ok()      { echo -e "${GREEN}✓ $*${NC}"; }
warn()    { echo -e "${YELLOW}⚠ $*${NC}"; }
ask()     { echo -e "${BOLD}$*${NC}"; }
die()     { echo -e "${RED}✗ $*${NC}" >&2; exit 1; }

# ─── Guards ───────────────────────────────────────────────────────────────────
[ -f "$PY" ] || die "Python ADB client not found. Run: ./setup.sh --no-launcher  first."
command -v nc >/dev/null 2>&1 || die "'nc' not found. On macOS: brew install netcat"
mkdir -p "$SHOTS_DIR"

# ─── Helpers ──────────────────────────────────────────────────────────────────
shot() {
    local name="$1" file="$SHOTS_DIR/${name}.png"
    info "Screenshot → $file"
    "$PY" -I tools/tv.py --shot "$file" 2>/dev/null && ok "Saved: $file" || warn "Screenshot failed (TV asleep?)"
    command -v open >/dev/null 2>&1 && open "$file" 2>/dev/null || true
}
adb_shell() { "$PY" -I tools/tv.py "$@"; }

# ─── Banner ───────────────────────────────────────────────────────────────────
echo ""
echo -e "${BOLD}╔══════════════════════════════════════════════════╗"
printf  "║  %-48s║\n" "  ${DEVICE_LABEL} — setup & debloat"
echo -e "╚══════════════════════════════════════════════════╝${NC}"
echo ""

# ─── 1. Connect & probe ───────────────────────────────────────────────────────
info "Saving TV IP: $TV_HOST"
echo "$TV_HOST" > tools/.tv_host

info "Connecting to $TV_HOST:5555 …"
"$PY" -I tools/tv.py --probe 2>/dev/null || {
    warn "Connection failed."
    echo ""
    echo "Check:"
    echo "  1. Settings → System → About → tap Build 7× → Developer options → USB debugging ON"
    echo "  2. 'Allow USB debugging?' dialog on the TV — accept it"
    echo "  3. TV is on the same Wi-Fi as this computer"
    echo "  4. Firewall allows port 5555 to $TV_HOST"
    exit 1
}

shot "00_initial_home"

MANUFACTURER=$(adb_shell 'getprop ro.product.manufacturer' | tr -d '[:space:]')
MODEL=$(adb_shell 'getprop ro.product.model' | tr -d '[:space:]')
ANDROID_VER=$(adb_shell 'getprop ro.build.version.release' | tr -d '[:space:]')
SDK=$(adb_shell 'getprop ro.build.version.sdk' | tr -d '[:space:]')
BUILD=$(adb_shell 'getprop ro.build.display.id' | tr -d '[:space:]')

echo ""
echo -e "${BOLD}Device info:${NC}"
echo "  Manufacturer : $MANUFACTURER"
echo "  Model        : $MODEL"
echo "  Android      : $ANDROID_VER  (SDK $SDK)"
echo "  Build        : $BUILD"
echo ""

if [ "${MODE:-}" = "--probe" ]; then
    info "All installed packages:"
    adb_shell 'pm list packages' | sed 's/^package://' | sort
    exit 0
fi

# ─── 2. Back up ───────────────────────────────────────────────────────────────
BACKUP_DIR="examples/${DEVICE_SLUG}/backup_$(date +%Y%m%d_%H%M%S)"
mkdir -p "$BACKUP_DIR"
info "Backing up → $BACKUP_DIR/"
adb_shell 'pm list packages -f' | sed 's|^package:||' | sort > "$BACKUP_DIR/packages_all.txt"
adb_shell 'pm list packages -d' | sed 's|^package:||' | sort > "$BACKUP_DIR/packages_disabled.txt"
adb_shell 'getprop' > "$BACKUP_DIR/getprop.txt" 2>/dev/null || true
adb_shell 'cmd package query-activities -a android.intent.action.MAIN -c android.intent.category.HOME' \
    > "$BACKUP_DIR/home_activity.txt" 2>/dev/null || true
ok "Backup saved to $BACKUP_DIR"

ALL_PKGS=$(adb_shell 'pm list packages' | sed 's/^package://' | sort)

# ─── 3. Discover manufacturer / ad packages ───────────────────────────────────
info "Scanning installed packages for telemetry and ads …"
MFG_LOWER=$(echo "$MANUFACTURER" | tr '[:upper:]' '[:lower:]')

# Combine caller's prefix with auto-detected manufacturer name
DETECT_PATTERN="^com\.(${MFG_LOWER}|${MFG_PKG_PREFIX:-__nomatch__}|amlogic|hisilicon|realtek|allwinner|mstar|novatek|sunplus|actions\.atm|aw\.|rk\.|rockchip)\."

DETECTED_BLOAT=()
while IFS= read -r pkg; do
    pkg=$(echo "$pkg" | tr -d '[:space:]')
    [ -z "$pkg" ] && continue
    # Skip critical system packages
    case "$pkg" in
        com.google.android.gms|com.google.android.gsf|com.google.android.inputmethod.*| \
        com.android.systemui|com.android.settings|android|com.android.phone| \
        com.google.android.ext.*|com.google.android.permissioncontroller| \
        com.google.android.webview|com.android.vending|com.google.android.packageinstaller)
            continue ;;
    esac
    # Manufacturer prefix match
    echo "$pkg" | grep -qiE "$DETECT_PATTERN" 2>/dev/null && { DETECTED_BLOAT+=("$pkg"); continue; }
    # Generic ad/telemetry pattern regardless of brand
    echo "$pkg" | grep -qiE "\.(ad|ads|adservice|analytics|telemetry|tracking|statistics|stat\b|bi\b|beacon|datacolect|crashreport|feedback|diagnos|push\.service|messagebox|promo|recommend|contentrec|channel|waterfall|partner|esticker|hotelmenu|miracast|multiscreen|tcast|report\b)\b" 2>/dev/null && DETECTED_BLOAT+=("$pkg") || true
done <<< "$ALL_PKGS"

readarray -t DETECTED_BLOAT < <(printf '%s\n' "${DETECTED_BLOAT[@]:-}" | sort -u | grep -v '^$' || true)

# ─── 4. Interactive questions ─────────────────────────────────────────────────
if [ "${MODE:-}" != "--launcher-only" ]; then
    echo ""
    echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e " Step 1 of 3: Debloat — a few quick questions${NC}"
    echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""

    USER_DISABLE=()
    USER_KEEP=()

    q() {   # q PKG "question" default-y/n
        local pkg="$1" question="$2" default="${3:-n}"
        echo "$ALL_PKGS" | grep -qx "$pkg" || return 0  # skip if not installed
        ask "[$pkg]"
        echo "  $question"
        printf "  Disable it? (y=yes / n=keep) [${default}]: "
        read -r ans </dev/tty
        ans="${ans:-$default}"
        [[ "$ans" =~ ^[Yy] ]] && USER_DISABLE+=("$pkg") || USER_KEEP+=("$pkg")
        echo ""
    }

    q "com.google.android.apps.mediashell"  "Chromecast built-in — do you cast video from phone/laptop to this TV?" "n"
    q "com.google.android.videos"           "Google Play Movies — do you buy/rent movies from Google?" "y"
    q "com.google.android.play.games"       "Google Play Games — do you play games on this TV?" "y"
    q "com.google.android.youtube.tv"       "YouTube TV app — you can always reinstall from Play Store." "n"

    # Batch-ask about detected manufacturer packages
    if [ ${#DETECTED_BLOAT[@]} -gt 0 ]; then
        echo ""
        warn "Found ${#DETECTED_BLOAT[@]} manufacturer/chipset packages that look like telemetry or ads:"
        printf '  %s\n' "${DETECTED_BLOAT[@]}"
        echo ""
        ask "Disable ALL of them? (recommended — reversible with restore.sh)"
        printf "  [Y/n]: "
        read -r ans </dev/tty
        echo ""
        [[ "${ans:-Y}" =~ ^[Yy] ]] || [ -z "${ans:-}" ] && USER_DISABLE+=("${DETECTED_BLOAT[@]}")
    fi

    # Always-disable list (setupwraith, silent auto-installer, feedback, dreamx ads)
    ALWAYS_DISABLE=(
        "android.autoinstalls.config.google.gtvpai"
        "com.google.android.tungsten.setupwraith"
        "com.google.android.feedback"
        "com.google.android.apps.tv.dreamx"
    )

    # Write final debloat list
    {
        echo "# ${DEVICE_LABEL} debloat list — generated $(date)"
        echo "# TV: $TV_HOST  |  $MANUFACTURER $MODEL  |  Android $ANDROID_VER (SDK $SDK)"
        echo "# Apply: tools/disable.sh $DEBLOAT_LIST"
        echo "# Undo:  tools/restore.sh $DEBLOAT_LIST"
        echo ""
        echo "# ── Always disable ─────────────────────────────────────────────────────────"
        for pkg in "${ALWAYS_DISABLE[@]}"; do
            echo "$ALL_PKGS" | grep -qx "$pkg" && echo "$pkg" || true
        done
        echo ""
        echo "# ── User chose to disable ──────────────────────────────────────────────────"
        printf '%s\n' "${USER_DISABLE[@]:-}" | sort -u | grep -v '^$' || true
    } > "$DEBLOAT_LIST"
    ok "Debloat list: $DEBLOAT_LIST"

    echo ""
    info "Applying debloat …"
    shot "01_before_debloat"

    grep -vE '^\s*(#|$)' "$DEBLOAT_LIST" | while IFS= read -r pkg; do
        pkg=$(echo "$pkg" | awk '{print $1}')
        [ -z "$pkg" ] && continue
        echo -n "  disabling $pkg … "
        result=$(adb_shell "pm disable-user --user 0 $pkg" 2>&1 || true)
        echo "$result" | grep -qi "disabled\|changed\|unknown" && echo "ok" || echo "→ ${result}"
    done

    shot "02_after_debloat"
    ok "Debloat complete."
fi

# ─── 5. Dock: pick streaming apps ─────────────────────────────────────────────
if [ "${MODE:-}" != "--debloat-only" ]; then
    echo ""
    echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e " Step 2 of 3: Launcher dock — pick your favourites${NC}"
    echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""

    declare -A STREAMING=(
        ["netflix"]="com.netflix.ninja"
        ["youtube"]="com.google.android.youtube.tv"
        ["prime video"]="com.amazon.amazonvideo.livingroom"
        ["apple tv+"]="com.apple.atve.androidtv.appletv"
        ["disney+"]="com.disney.disneyplus"
        ["hbo max/max"]="com.hbo.hbonow"
        ["hulu"]="com.hulu.plus"
        ["plex"]="com.plexapp.android"
        ["vlc"]="org.videolan.vlc"
        ["kodi"]="org.xbmc.kodi"
        ["twitch"]="tv.twitch.android.app"
        ["spotify"]="com.spotify.tv.android"
        ["hotstar"]="in.startv.hotstar"
    )

    echo "Streaming apps (✓ = already installed):"
    i=1
    declare -a _NAMES=() _PKGS=()
    for name in "${!STREAMING[@]}"; do
        pkg="${STREAMING[$name]}"
        installed=""
        echo "$ALL_PKGS" | grep -qx "$pkg" 2>/dev/null && installed=" ✓"
        printf "  [%2d] %s%s\n" "$i" "$name" "$installed"
        _NAMES+=("$name"); _PKGS+=("$pkg")
        i=$((i+1))
    done
    echo ""
    ask "Enter numbers (space-separated) for dock apps, left to right (max 6):"
    printf "  > "
    read -r choices </dev/tty; echo ""

    DOCK_PKGS=()
    for n in $choices; do
        idx=$((n-1))
        [ "$idx" -ge 0 ] && [ "$idx" -lt ${#_PKGS[@]} ] && DOCK_PKGS+=("${_PKGS[$idx]}")
    done

    # Build dock XML
    DOCK_XML=""
    for pkg in "${DOCK_PKGS[@]}"; do
        DOCK_XML+="        <item>$pkg</item>"$'\n'
    done

    # Detect live-TV and input-picker packages
    LIVE_TV_PKG=""; INPUT_PKG=""; MFG_HIDDEN_XML=""
    for c in "com.mediatek.wwtv.tvcenter" "com.google.android.tv" "com.tcl.tv" "com.hisense.tv" "com.jmgo.tv" "com.amlogic.tv"; do
        echo "$ALL_PKGS" | grep -qx "$c" && { LIVE_TV_PKG="$c"; break; } || true
    done
    for c in "com.tcl.suspension" "com.mediatek.inputpicker" "com.hisense.inputsource" "com.jmgo.inputsource"; do
        echo "$ALL_PKGS" | grep -qx "$c" && { INPUT_PKG="$c"; break; } || true
    done
    for c in "com.jmgo.launcher" "com.jmgo.osd" "com.tcl.tv" "com.tcl.suspension" "com.hisense.tvlauncher" "com.amlogic.launcher3"; do
        echo "$ALL_PKGS" | grep -qx "$c" && MFG_HIDDEN_XML+="        <item>$c</item>"$'\n' || true
    done

    cat > "launcher/res/values/config.xml" <<XMLEOF
<?xml version="1.0" encoding="utf-8"?>
<!--
  Launcher settings for ${DEVICE_LABEL} (${MANUFACTURER} ${MODEL}).
  Edit, then run: launcher/build-and-install.sh
-->
<resources>
    <string-array name="dock_apps">
${DOCK_XML}    </string-array>

    <string-array name="hidden_apps">
${MFG_HIDDEN_XML}    </string-array>

    <string name="live_tv_package" translatable="false">${LIVE_TV_PKG}</string>
    <string name="input_picker_package" translatable="false">${INPUT_PKG}</string>
    <integer name="columns">5</integer>
</resources>
XMLEOF
    ok "config.xml written with your dock"
fi

# ─── 6. Build + install launcher ──────────────────────────────────────────────
if [ "${MODE:-}" != "--debloat-only" ]; then
    echo ""
    echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e " Step 3 of 3: Build and install the launcher${NC}"
    echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""

    # Detect stock launcher to disable
    if [ -z "${STOCK_LAUNCHER:-}" ]; then
        for c in "com.google.android.apps.tv.launcherx/.home.HomeActivity" \
                 "com.google.android.tvlauncher/.MainActivity" \
                 "com.jmgo.launcher/.MainActivity" \
                 "com.hisense.tvlauncher/.MainActivity" \
                 "com.amlogic.launcher3/.Launcher"; do
            pkg="${c%%/*}"
            echo "$ALL_PKGS" | grep -qx "$pkg" && { STOCK_LAUNCHER="$c"; break; } || true
        done
    fi
    [ -n "${STOCK_LAUNCHER:-}" ] && export STOCK_LAUNCHER

    info "Building APK …"
    launcher/build-and-install.sh

    shot "03_new_launcher"
    ok "Launcher installed."

    info "Testing Home button from inside Settings …"
    adb_shell "am start -n com.android.tv.settings/.MainSettings" >/dev/null 2>&1 || true
    sleep 2
    adb_shell "input keyevent KEYCODE_HOME" >/dev/null 2>&1 || true
    sleep 2
    shot "04_home_from_settings"
    ok "Home key test — check screenshot 04_home_from_settings.png"
fi

# ─── 7. Write restore script ──────────────────────────────────────────────────
# Capture STOCK_LAUNCHER for restore; default to empty string if not set
_STOCK="${STOCK_LAUNCHER:-}"

cat > "$RESTORE_SCRIPT" <<BASH
#!/usr/bin/env bash
# Restore: ${DEVICE_LABEL} (${MANUFACTURER} ${MODEL})
# Generated: $(date)
# Run from the repo root: bash ${RESTORE_SCRIPT}
set -euo pipefail
cd "\$(dirname "\$0")/../.."
PY="tools/venv/bin/python"
echo "Re-enabling packages …"
grep -vE '^\s*(#|\$)' "${DEBLOAT_LIST}" | while IFS= read -r pkg; do
    pkg=\$(echo "\$pkg" | awk '{print \$1}')
    [ -z "\$pkg" ] && continue
    echo -n "  enabling \$pkg … "
    "\$PY" -I tools/tv.py "pm enable \$pkg" 2>&1 || true
done
echo "Restoring stock launcher …"
{
    echo "pm enable com.google.android.tungsten.setupwraith"
${_STOCK:+    echo "pm enable ${_STOCK%%/*}"}
${_STOCK:+    echo "cmd package set-home-activity --user 0 ${_STOCK}"}
    echo "input keyevent KEYCODE_HOME"
} | "\$PY" -I tools/tv.py --batch
echo "Done. Press Home on the remote."
BASH
chmod +x "$RESTORE_SCRIPT"
ok "Restore script: $RESTORE_SCRIPT"

# ─── 8. Summary ───────────────────────────────────────────────────────────────
echo ""
echo -e "${GREEN}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo -e "  All done on ${DEVICE_LABEL}!${NC}"
echo ""
echo -e "  Debloat list : ${BOLD}${DEBLOAT_LIST}${NC}"
echo -e "  Restore with : ${BOLD}bash ${RESTORE_SCRIPT}${NC}"
echo -e "  Backup       : ${BOLD}${BACKUP_DIR}/${NC}"
echo -e "  Screenshots  : ${BOLD}${SHOTS_DIR}/${NC}"
echo ""
echo "  Change dock   : edit launcher/res/values/config.xml → launcher/build-and-install.sh"
echo "  Add wallpapers: drop 1920×1080 JPEGs into launcher/assets/wallpapers/ → rebuild"
echo -e "${GREEN}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
