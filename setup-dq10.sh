#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# setup-dq10.sh  — Interactive end-to-end setup for the DQ10 Android TV
#
# Modes:
#   ./setup-dq10.sh                 full interactive run
#   ./setup-dq10.sh --probe         just show device info + installed packages
#   ./setup-dq10.sh --debloat-only  skip launcher build/install
#   ./setup-dq10.sh --launcher-only skip debloat
#
# Prerequisites (once): run ./setup.sh to install the Python ADB client and SDK.
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail
cd "$(dirname "$0")"

TV_HOST="${TV_HOST:-192.168.1.112}"
PY="tools/venv/bin/python"
DEBLOAT_LIST="examples/dq10/debloat.txt"
RESTORE_SCRIPT="examples/dq10/restore.sh"
SHOTS_DIR="examples/dq10/screenshots"
MODE="${1:-}"

RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'
info()    { echo -e "${CYAN}▶ $*${NC}"; }
ok()      { echo -e "${GREEN}✓ $*${NC}"; }
warn()    { echo -e "${YELLOW}⚠ $*${NC}"; }
ask()     { echo -e "${BOLD}$*${NC}"; }         # question heading
die()     { echo -e "${RED}✗ $*${NC}" >&2; exit 1; }

# ─── 0. Guard-rails ──────────────────────────────────────────────────────────
[ -f "$PY" ] || die "Python ADB client not found. Run: ./setup.sh --no-launcher  first."
command -v nc >/dev/null || die "nc (netcat) not found. brew install netcat"
mkdir -p "$SHOTS_DIR"

# ─── 1. Save a screenshot, open it, return filename ──────────────────────────
shot() {
    local name="$1" file="$SHOTS_DIR/${name}.png"
    info "Taking screenshot → $file"
    "$PY" -I tools/tv.py --shot "$file" 2>/dev/null && ok "Screenshot saved: $file" || warn "Screenshot failed (TV asleep?)"
    # Try to open it on macOS
    command -v open >/dev/null 2>&1 && open "$file" 2>/dev/null || true
}

# ─── 2. Run one or more ADB shell commands ───────────────────────────────────
adb_shell() { "$PY" -I tools/tv.py "$@"; }
adb_batch() { "$PY" -I tools/tv.py --batch; }

# ─── 3. Connect & probe ───────────────────────────────────────────────────────
echo ""
echo -e "${BOLD}╔══════════════════════════════════════════════════╗"
echo -e "║   DQ10 Android TV — setup & debloat            ║"
echo -e "╚══════════════════════════════════════════════════╝${NC}"
echo ""

info "Saving TV IP: $TV_HOST"
echo "$TV_HOST" > tools/.tv_host

info "Connecting to $TV_HOST:5555 …"
"$PY" -I tools/tv.py --probe || {
    warn "Connection failed."
    echo ""
    echo "Check:"
    echo "  1. TV Settings → System → About → tap Build 7× → Developer options → USB debugging ON"
    echo "  2. 'Allow USB debugging?' dialog on the TV — accept it"
    echo "  3. TV is on the same Wi-Fi as this computer"
    echo "  4. No firewall between this computer and 192.168.1.112:5555"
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

[ "$MODE" = "--probe" ] && {
    info "All installed packages:"
    adb_shell 'pm list packages' | sed 's/^package://' | sort
    exit 0
}

# ─── 4. Back up: package list + current settings ─────────────────────────────
BACKUP_DIR="examples/dq10/backup_$(date +%Y%m%d_%H%M%S)"
mkdir -p "$BACKUP_DIR"
info "Backing up package list → $BACKUP_DIR/packages_all.txt"
adb_shell 'pm list packages -f' | sed 's|^package:||' | sort > "$BACKUP_DIR/packages_all.txt"
adb_shell 'pm list packages -d' | sed 's|^package:||' | sort > "$BACKUP_DIR/packages_disabled.txt"
adb_shell 'getprop' > "$BACKUP_DIR/getprop.txt" 2>/dev/null || true
adb_shell 'cmd package query-activities -a android.intent.action.MAIN -c android.intent.category.HOME' \
    > "$BACKUP_DIR/home_activity.txt" 2>/dev/null || true
ok "Backup saved to $BACKUP_DIR"
echo "  Restore anytime: tools/restore.sh $DEBLOAT_LIST"

# ─── 5. Discover manufacturer packages ───────────────────────────────────────
echo ""
info "Discovering packages on this device …"
ALL_PKGS=$(adb_shell 'pm list packages' | sed 's/^package://' | sort)

# Packages we always disable (no question asked)
ALWAYS_DISABLE=(
    "android.autoinstalls.config.google.gtvpai"
    "com.google.android.tungsten.setupwraith"
    "com.google.android.feedback"
    "com.google.android.apps.tv.dreamx"
)

# Packages we ask about
declare -A ASK_PKGS=(
    ["com.google.android.apps.mediashell"]="Chromecast built-in — do you cast from phone/laptop to the TV?"
    ["com.google.android.videos"]="Google TV / Play Movies storefront — do you rent/buy movies from Google?"
    ["com.google.android.play.games"]="Google Play Games — do you play Android games on this TV?"
    ["com.google.android.youtube.tv"]="YouTube for TV — do you use YouTube on this TV?"
    ["com.google.android.gms"]="Google Play Services — KEEP this, the TV needs it"
    ["com.google.android.gsf"]="Google Services Framework — KEEP this"
)

# Auto-detect manufacturer bloat by prefix
MFG_LOWER=$(echo "$MANUFACTURER" | tr '[:upper:]' '[:lower:]')
DETECTED_BLOAT=()

while IFS= read -r pkg; do
    pkg=$(echo "$pkg" | tr -d '[:space:]')
    [ -z "$pkg" ] && continue

    # Skip system-critical packages
    case "$pkg" in
        com.google.android.gms|com.google.android.gsf|com.google.android.inputmethod.*| \
        com.android.systemui|com.android.settings|android|com.android.phone| \
        com.google.android.ext.*|com.google.android.permissioncontroller| \
        com.google.android.webview|com.android.vending|com.google.android.packageinstaller)
            continue ;;
    esac

    # Manufacturer prefix detection
    if echo "$pkg" | grep -qiE "^com\.(${MFG_LOWER}|amlogic|hisilicon|realtek|allwinner|mediatek\.wwtv\.tvcenter|mstar|novatek|sunplus|actions\.atm|aw\.|rk\.|rockchip)\." 2>/dev/null; then
        DETECTED_BLOAT+=("$pkg")
    fi

    # Known ad/telemetry patterns regardless of brand
    if echo "$pkg" | grep -qiE "\.(ad|ads|adservice|analytics|telemetry|tracking|statistics|stats|bi\.|beacon|datacolect|crashreport|feedback|diagnos|push\.service|messagebox|promo|recommend|contentrec|channel|waterfall|partner|esticker|hotelmenu|miracast|multiscreen|tcast|t-cast)\b" 2>/dev/null; then
        DETECTED_BLOAT+=("$pkg")
    fi
done <<< "$ALL_PKGS"

# Deduplicate
readarray -t DETECTED_BLOAT < <(printf '%s\n' "${DETECTED_BLOAT[@]}" | sort -u)

# ─── 6. Interactive questions ─────────────────────────────────────────────────
if [ "$MODE" != "--launcher-only" ]; then
    echo ""
    echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e " Step 1 of 3: Debloat — a few quick questions${NC}"
    echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""

    USER_DISABLE=()   # will be disabled
    USER_KEEP=()      # explicitly kept

    q() {
        # q PKG "question" "default: y/n"
        local pkg="$1" question="$2" default="${3:-n}"
        # Only ask if the package is actually installed
        echo "$ALL_PKGS" | grep -qx "$pkg" || return 0
        ask "[$pkg]"
        echo "  $question"
        printf "  Disable it? (y=yes, n=keep) [${default}]: "
        read -r ans </dev/tty
        ans="${ans:-$default}"
        if [[ "$ans" =~ ^[Yy] ]]; then
            USER_DISABLE+=("$pkg")
        else
            USER_KEEP+=("$pkg")
        fi
        echo ""
    }

    q "com.google.android.apps.mediashell"  "Chromecast built-in — cast video from phone/laptop to TV?" "n"
    q "com.google.android.videos"           "Google Play Movies / TV — buy or rent movies from Google?" "y"
    q "com.google.android.play.games"       "Google Play Games — games on the TV?" "y"
    q "com.google.android.youtube.tv"       "YouTube TV app — you can always reinstall from Play Store." "n"

    # Ask about each detected manufacturer package (batch them)
    if [ ${#DETECTED_BLOAT[@]} -gt 0 ]; then
        echo ""
        warn "Found ${#DETECTED_BLOAT[@]} manufacturer/chipset packages that look like telemetry or ads:"
        printf '  %s\n' "${DETECTED_BLOAT[@]}"
        echo ""
        ask "Disable ALL of them? (recommended — they're all reversible)"
        printf "  [Y/n]: "
        read -r ans </dev/tty
        echo ""
        if [[ "${ans:-Y}" =~ ^[Yy] ]] || [ -z "${ans:-}" ]; then
            USER_DISABLE+=("${DETECTED_BLOAT[@]}")
        fi
    fi
fi

# ─── 7. Write final debloat list ─────────────────────────────────────────────
if [ "$MODE" != "--launcher-only" ]; then
    {
        echo "# DQ10 debloat list — generated $(date)"
        echo "# TV: $TV_HOST  |  $MANUFACTURER $MODEL  |  Android $ANDROID_VER (SDK $SDK)"
        echo "# Apply: tools/disable.sh $DEBLOAT_LIST"
        echo "# Undo:  tools/restore.sh $DEBLOAT_LIST"
        echo ""
        echo "# ── Always disable ──────────────────────────────────────────────────────────"
        for pkg in "${ALWAYS_DISABLE[@]}"; do
            echo "$ALL_PKGS" | grep -qx "$pkg" && echo "$pkg" || true
        done
        echo ""
        echo "# ── User chose to disable ──────────────────────────────────────────────────"
        printf '%s\n' "${USER_DISABLE[@]}" | sort -u
    } > "$DEBLOAT_LIST"
    ok "Debloat list written: $DEBLOAT_LIST"

    echo ""
    info "Applying debloat list (each package disabled separately) …"
    shot "01_before_debloat"

    grep -vE '^\s*(#|$)' "$DEBLOAT_LIST" | while IFS= read -r pkg; do
        pkg=$(echo "$pkg" | awk '{print $1}')
        [ -z "$pkg" ] && continue
        echo -n "  disabling $pkg … "
        result=$(adb_shell "pm disable-user --user 0 $pkg" 2>&1 || true)
        echo "$result" | grep -qi "disabled\|changed\|unknown" && echo "ok" || echo "skipped (${result})"
    done

    shot "02_after_debloat"
    ok "Debloat complete."
fi

# ─── 8. Dock: ask which streaming apps to pin ────────────────────────────────
if [ "$MODE" != "--debloat-only" ]; then
    echo ""
    echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e " Step 2 of 3: Launcher dock — pick your 5 favourites${NC}"
    echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""

    declare -A STREAMING=(
        ["netflix"]="com.netflix.ninja"
        ["youtube"]="com.google.android.youtube.tv"
        ["prime"]="com.amazon.amazonvideo.livingroom"
        ["apple tv+"]="com.apple.atve.androidtv.appletv"
        ["disney+"]="com.disney.disneyplus"
        ["hotstar"]="in.startv.hotstar"
        ["hbo max/max"]="com.hbo.hbonow"
        ["hulu"]="com.hulu.plus"
        ["plex"]="com.plexapp.android"
        ["vlc"]="org.videolan.vlc"
        ["kodi"]="org.xbmc.kodi"
        ["twitch"]="tv.twitch.android.app"
        ["spotify"]="com.spotify.tv.android"
    )

    echo "Available streaming apps:"
    i=1
    declare -a APP_NAMES=()
    declare -a APP_PKGS=()
    for name in "${!STREAMING[@]}"; do
        pkg="${STREAMING[$name]}"
        if echo "$ALL_PKGS" | grep -qx "$pkg" 2>/dev/null; then
            echo "  [$i] $name  ($pkg)  — installed ✓"
        else
            echo "  [$i] $name  ($pkg)"
        fi
        APP_NAMES+=("$name")
        APP_PKGS+=("$pkg")
        i=$((i+1))
    done

    echo ""
    ask "Enter numbers (1-$((i-1))) separated by spaces for your dock apps (max 6, left to right):"
    printf "  > "
    read -r choices </dev/tty
    echo ""

    DOCK_PKGS=()
    for n in $choices; do
        idx=$((n-1))
        [ "$idx" -ge 0 ] && [ "$idx" -lt ${#APP_PKGS[@]} ] && DOCK_PKGS+=("${APP_PKGS[$idx]}")
    done

    # Rewrite config.xml with chosen dock
    CONFIG="launcher/res/values/config.xml"
    DOCK_XML=""
    for pkg in "${DOCK_PKGS[@]}"; do
        DOCK_XML+="        <item>$pkg</item>"$'\n'
    done

    # Detect live TV package
    LIVE_TV_PKG=""
    for candidate in "com.mediatek.wwtv.tvcenter" "com.google.android.tv" "com.tcl.tv" "com.hisense.tv" "com.amlogic.tv"; do
        echo "$ALL_PKGS" | grep -qx "$candidate" && { LIVE_TV_PKG="$candidate"; break; } || true
    done

    # Detect input picker
    INPUT_PKG=""
    for candidate in "com.tcl.suspension" "com.mediatek.inputpicker" "com.hisense.inputsource"; do
        echo "$ALL_PKGS" | grep -qx "$candidate" && { INPUT_PKG="$candidate"; break; } || true
    done

    # Detect manufacturer hidden apps
    MFG_HIDDEN=""
    for candidate in "com.tcl.tv" "com.tcl.suspension" "com.tcl.t_solo" "com.tcl.dashboard" \
                     "com.hisense.tvlauncher" "com.amlogic.launcher3" "com.mediatek.wwtv.settings"; do
        echo "$ALL_PKGS" | grep -qx "$candidate" && MFG_HIDDEN+="        <item>$candidate</item>"$'\n' || true
    done

    cat > "$CONFIG" <<XMLEOF
<?xml version="1.0" encoding="utf-8"?>
<!--
  Launcher settings for DQ10 (${MANUFACTURER} ${MODEL}).
  Edit, then run launcher/build-and-install.sh to rebuild and push to the TV.
-->
<resources>
    <!-- Dock apps, left to right. Apps that aren't installed are silently skipped. -->
    <string-array name="dock_apps">
${DOCK_XML}    </string-array>

    <!-- Never shown as tiles: system helpers, and the Live TV app. -->
    <string-array name="hidden_apps">
${MFG_HIDDEN}    </string-array>

    <!-- The TV's Live TV / tuner app. Empty to leave it out of the Inputs menu. -->
    <string name="live_tv_package" translatable="false">${LIVE_TV_PKG}</string>

    <!-- Manufacturer source picker. -->
    <string name="input_picker_package" translatable="false">${INPUT_PKG}</string>

    <!-- Tiles per row in the grid. 5 looks good on 1080p; use 6 on 4K. -->
    <integer name="columns">5</integer>
</resources>
XMLEOF
    ok "config.xml updated with your dock"
fi

# ─── 9. Build + install launcher ─────────────────────────────────────────────
if [ "$MODE" != "--debloat-only" ]; then
    echo ""
    echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e " Step 3 of 3: Build and install the launcher${NC}"
    echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""

    # Detect stock launcher to disable
    STOCK_LAUNCHER=""
    for candidate in "com.google.android.apps.tv.launcherx" "com.google.android.tvlauncher" \
                     "com.hisense.tvlauncher" "com.amlogic.launcher3" "com.tcl.launcher"; do
        echo "$ALL_PKGS" | grep -qx "$candidate" && { STOCK_LAUNCHER="$candidate"; break; } || true
    done
    [ -n "$STOCK_LAUNCHER" ] && export STOCK_LAUNCHER

    info "Building APK …"
    launcher/build-and-install.sh

    shot "03_new_launcher"
    ok "Launcher installed."

    echo ""
    info "Testing Home button response …"
    adb_shell "am start -n com.android.tv.settings/.MainSettings" >/dev/null 2>&1 || true
    sleep 2
    adb_shell "input keyevent KEYCODE_HOME" >/dev/null 2>&1 || true
    sleep 2
    shot "04_home_from_settings"
    ok "Home key test done — check screenshot 04_home_from_settings.png"
fi

# ─── 10. Write restore script ─────────────────────────────────────────────────
cat > "$RESTORE_SCRIPT" <<BASH
#!/usr/bin/env bash
# Restore script for DQ10 (${MANUFACTURER} ${MODEL})
# Generated: $(date)
# Run from the repo root: bash $RESTORE_SCRIPT
set -euo pipefail
cd "\$(dirname "\$0")/../.."
PY="tools/venv/bin/python"

echo "Re-enabling all disabled packages …"
grep -vE '^\s*(#|\$)' "$DEBLOAT_LIST" | while IFS= read -r pkg; do
    pkg=\$(echo "\$pkg" | awk '{print \$1}')
    [ -z "\$pkg" ] && continue
    echo -n "  enabling \$pkg … "
    result=\$("\$PY" -I tools/tv.py "pm enable \$pkg" 2>&1 || true)
    echo "\$result"
done

echo "Re-enabling setup app and stock launcher …"
{
    echo "pm enable com.google.android.tungsten.setupwraith"
${STOCK_LAUNCHER:+    echo "pm enable $STOCK_LAUNCHER"}
${STOCK_LAUNCHER:+    echo "cmd package set-home-activity --user 0 ${STOCK_LAUNCHER}/.home.HomeActivity"}
    echo "input keyevent KEYCODE_HOME"
} | "\$PY" -I tools/tv.py --batch

echo "Done. Press Home on the remote — you should see the original launcher."
BASH
chmod +x "$RESTORE_SCRIPT"
ok "Restore script: $RESTORE_SCRIPT"

# ─── 11. Summary ─────────────────────────────────────────────────────────────
echo ""
echo -e "${GREEN}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo -e "  All done!${NC}"
echo ""
echo -e "  Debloat list : ${BOLD}${DEBLOAT_LIST}${NC}"
echo -e "  Restore with : ${BOLD}bash ${RESTORE_SCRIPT}${NC}"
echo -e "  Backup       : ${BOLD}${BACKUP_DIR}/${NC}"
echo -e "  Screenshots  : ${BOLD}${SHOTS_DIR}/${NC}"
echo ""
echo "  To change dock apps: edit launcher/res/values/config.xml"
echo "  then run: launcher/build-and-install.sh"
echo ""
echo "  To add wallpapers: drop 1920×1080 JPEGs into launcher/assets/wallpapers/"
echo "  then run: launcher/build-and-install.sh"
echo -e "${GREEN}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
