#!/system/bin/sh
# ============================================================================
#  ZPERFOMANCE  -  core engine (grimrf)
#  Plugin GrimFox NON-ROOT (shell uid 2000 / ADB). Tetap jalan di mode root.
#
#  - Renderer UI global (HWUI: SkiaGL / SkiaVK) + override per game
#  - Driver grafis per game (ANGLE / driver sistem / Game Driver / Prerelease)
#  - Game Mode Android 12+ (+ downscale & batas FPS Android 13+)
#  - Freeze semua aplikasi user SELAIN game yang dipilih (4 mode) + auto restore
#  - Tweak sesi game yang otomatis dipulihkan (refresh rate, animasi, DND, dll)
#  - Daemon deteksi game otomatis, watchdog, state crash-safe & recovery saat boot
#
#  Pemakaian CLI : grimrf help
# ============================================================================

# ---------- 0. Jalankan di BusyBox GrimFox (toolset konsisten) -------------
if [ -z "$GRF_BB" ]; then
  for _bb in "${GRIMFOXBIN:-/nonexistent}/busybox" "${GRIMFOXDIR:-/nonexistent}/bin/busybox" "${AXERONDIR:-/nonexistent}/bin/busybox"; do
    if [ -x "$_bb" ]; then
      GRF_BB=1; ASH_STANDALONE=1; export GRF_BB ASH_STANDALONE
      exec "$_bb" sh "$0" "$@"
    fi
  done
  GRF_BB=0; export GRF_BB
fi

# ---------- 1. Path & konstanta ----------------------------------------------
VERSION="1.7.0"
MODID="grim_render_freeze_pro"
case "$0" in /*) SELF="$0" ;; *) SELF="$(pwd)/$0" ;; esac
SCRIPTDIR="${SELF%/*}"
MODDIR="${SCRIPTDIR%/scripts}"
# Folder data SELALU diturunkan dari lokasi plugin, bukan dari env, supaya WebUI,
# daemon, service.sh & CLI dijamin membaca file yang SAMA (sumber utama desync v1.0).
case "$MODDIR" in
  */plugins/"$MODID"|*/plugins_update/"$MODID") BASE="${MODDIR%/plugins*/$MODID}" ;;
  *) BASE="${AXERONDIR:-${GRIMFOXDIR:-/data/local/tmp}}" ;;
esac
DATA="${GRF_DATA:-$BASE/data/$MODID}"     # di luar folder plugin -> aman saat update
STATE="$DATA/state"
CFG="$DATA/config.conf"
GAMES="$DATA/games.conf"
WL="$DATA/whitelist.conf"
LOG="$DATA/grimrf.log"
SESSION="$STATE/session"
FROZEN="$STATE/frozen.list"
TWEAKS="$STATE/tweaks.bak"
PIDF="$STATE/daemon.pid"
LOCKD="$STATE/lock"
CAPS="$STATE/caps"
STOPREQ="$STATE/stop.req"
SNOOZE="$STATE/snooze"
PS_BIN="${GRF_PS:-/system/bin/ps}"
PIDOF_BIN="${GRF_PIDOF:-/system/bin/pidof}"
CORE_PROTECT="com.grimfox.manager frb.axeron.manager com.android.inputmethod.latin com.google.android.inputmethod.latin com.samsung.android.honeyboard com.touchtype.swiftkey com.vivo.ime.vivoime com.android.dialer com.google.android.dialer com.android.phone com.android.server.telecom com.android.mms com.google.android.apps.messaging com.android.providers.telephony com.google.android.deskclock com.android.deskclock com.android.settings com.google.android.gms com.android.launcher3 com.miui.home com.sec.android.app.launcher moe.shizuku.privileged.api com.android.shell com.android.systemui com.bbk.launcher2 com.vivo.wallet com.vivo.pay com.vivo.upslide com.vivo.daemonService com.vivo.abe com.vivo.pem com.vivo.pushservice com.vivo.doubleinstance com.vivo.permissionmanager com.vivo.hiboard"
dyn_protect() {   # keyboard & launcher yang sedang dipakai ikut dilindungi
  local ime home out=""
  ime=$(settings get secure default_input_method 2>/dev/null); ime="${ime%%/*}"
  home=$(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME 2>/dev/null | tail -n1 | tr -d '\r'); home="${home%%/*}"
  for x in "$ime" "$home"; do
    case "$x" in ""|null|*[!A-Za-z0-9_.]*|*.) ;; *.*) out="$out $x" ;; esac
  done
  printf '%s' "$out"
}
CORE_PROTECT="$CORE_PROTECT $(dyn_protect)"
PKG_RE='^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$'
PROC_RE='^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+(:[A-Za-z0-9_.]+)?$'
PKGCACHE="$STATE/pkgs.cache"
LOCKED=0
WLD=0

mkdir -p "$STATE" 2>/dev/null
# migrasi v1.0: data mungkin tersimpan di fallback /data/local/tmp saat env GRIMFOXDIR kosong
if [ ! -s "$DATA/config.conf" ] && [ -z "$GRF_DATA" ] && [ "$BASE" != /data/local/tmp ] \
   && [ -s "/data/local/tmp/data/$MODID/config.conf" ]; then
  for _f in config.conf games.conf whitelist.conf; do
    [ -s "/data/local/tmp/data/$MODID/$_f" ] && cp -f "/data/local/tmp/data/$MODID/$_f" "$DATA/$_f" 2>/dev/null
  done
fi

# ---------- 2. Util -----------------------------------------------------------
now()     { date +%s; }
is_int()  { case "$1" in ''|*[!0-9]*) return 1 ;; esac; return 0; }
is_pkg()  { case "$1" in ''|*[!A-Za-z0-9._]*|.*|*.|*..*) return 1 ;; esac
            case "$1" in [A-Za-z]*.*) return 0 ;; esac; return 1; }
is_proc() { case "$1" in ''|*[!A-Za-z0-9._:]*) return 1 ;; esac
            case "$1" in [A-Za-z]*) return 0 ;; esac; return 1; }
jesc()    { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr -d '\r\n\t'; }

log() {
  printf '%s [%s] %s\n' "$(date '+%m-%d %H:%M:%S')" "$1" "$2" >> "$LOG" 2>/dev/null
}
log_rotate() {
  [ -f "$LOG" ] || return 0
  [ "$(wc -l < "$LOG" | tr -d ' ')" -gt 800 ] && { tail -n 400 "$LOG" > "$LOG.tmp" && mv -f "$LOG.tmp" "$LOG"; }
  return 0
}

SDK=$(getprop ro.build.version.sdk 2>/dev/null); is_int "$SDK" || SDK=0

if [ "$SDK" -ge 30 ]; then
  K_PROD=updatable_driver_production_opt_in_apps
  K_PRE=updatable_driver_prerelease_opt_in_apps
  K_OUT=updatable_driver_production_opt_out_apps
else
  K_PROD=game_driver_opt_in_apps
  K_PRE=game_driver_prerelease_opt_in_apps
  K_OUT=game_driver_opt_out_apps
fi

# settings get yang menormalkan "null" -> ""
sget() { local v; v=$(settings get "$1" "$2" 2>/dev/null); [ "$v" = "null" ] && v=""; printf '%s' "$v"; }

# Write-lock (reentrant) untuk SEMUA penulisan config/games/whitelist.
# v1.0: 2 tap cepat = 2 proses menulis "$CFG.tmp" bersamaan -> perubahan hilang.
wlock() {
  if [ "$WLD" -gt 0 ]; then WLD=$((WLD + 1)); return 0; fi
  local i=0 lp
  while ! mkdir "$STATE/wlock" 2>/dev/null; do
    lp=$(cat "$STATE/wlock/pid" 2>/dev/null)
    if [ -n "$lp" ] && ! kill -0 "$lp" 2>/dev/null; then rm -rf "$STATE/wlock"; continue; fi
    i=$((i + 1))
    if [ "$i" -ge 100 ]; then log WARN "wlock basi dipaksa lepas (${lp:-?})"; rm -rf "$STATE/wlock"; i=0; continue; fi
    sleep 0.1
  done
  echo $$ > "$STATE/wlock/pid"; WLD=1
}
wunlock() {
  if [ "$WLD" -gt 1 ]; then WLD=$((WLD - 1)); return 0; fi
  [ "$WLD" = 1 ] && rm -rf "$STATE/wlock"
  WLD=0
}

# ---------- 3. Konfigurasi ----------------------------------------------------
CFG_KEYS="auto_mode freeze_enabled freeze_mode freeze_scope watchdog grace_sec poll_sec hwui_renderer refresh_lock anim_scale msaa hw_overlay_off fixed_perf no_battery_saver dnd kill_bg notify protect_listeners daily_refresh daily_anim daily_press daily_phantom daily_maint no_headsup wifi_lowlat thermal_guard thermal_temp fps_monitor"

cfg_defaults() {
  C_auto_mode=1;        C_freeze_enabled=1;  C_freeze_mode=soft;   C_freeze_scope=all
  C_watchdog=1;         C_grace_sec=20;      C_poll_sec=3;         C_hwui_renderer=default
  C_refresh_lock=60;    C_anim_scale=0.5;    C_msaa=0;            C_hw_overlay_off=0
  C_fixed_perf=0;       C_no_battery_saver=1; C_dnd=0;             C_kill_bg=1
  C_notify=1;           C_protect_listeners=1
  C_daily_refresh=off;  C_daily_anim=default; C_daily_press=default; C_daily_phantom=0
  C_daily_maint=0;      C_no_headsup=0;      C_wifi_lowlat=0;     C_thermal_guard=0
  C_thermal_temp=44;    C_fps_monitor=1
}

cfg_valid() {
  case "$1" in
    auto_mode|freeze_enabled|watchdog|msaa|hw_overlay_off|fixed_perf|no_battery_saver|dnd|kill_bg|notify|protect_listeners|daily_phantom|daily_maint|no_headsup|wifi_lowlat|thermal_guard|fps_monitor)
      case "$2" in 0|1) return 0 ;; esac ;;
    freeze_mode)   case "$2" in soft|freezer|suspend|disable) return 0 ;; esac ;;
    freeze_scope)  case "$2" in running|all) return 0 ;; esac ;;
    grace_sec)     is_int "$2" && [ "$2" -ge 5 ] && [ "$2" -le 600 ] && return 0 ;;
    poll_sec)      is_int "$2" && [ "$2" -ge 1 ] && [ "$2" -le 30 ] && return 0 ;;
    hwui_renderer) case "$2" in default|skiagl|skiavk|opengl) return 0 ;; esac ;;
    refresh_lock)  case "$2" in 0|30|48|50|60|72|90|96|120|144|165|240) return 0 ;; esac ;;
    anim_scale)    case "$2" in default|0|0.25|0.5|0.75) return 0 ;; esac ;;
    daily_refresh) case "$2" in off|adaptive|max) return 0 ;; esac ;;
    daily_anim)    case "$2" in default|0.75|0.5|0.25) return 0 ;; esac ;;
    daily_press)   case "$2" in default|300|200) return 0 ;; esac ;;
    thermal_temp)  case "$2" in 40|42|44|46) return 0 ;; esac ;;
  esac
  return 1
}

cfg_load() {
  cfg_defaults
  [ -f "$CFG" ] || return 0
  local k v
  while IFS='=' read -r k v || [ -n "$k" ]; do
    case " $CFG_KEYS " in
      *" $k "*) cfg_valid "$k" "$v" && eval "C_$k=\$v" ;;
    esac
  done < "$CFG"
}

cfg_write() {   # key value (tanpa efek samping, atomik)
  local t="$CFG.tmp.$$"
  wlock
  touch "$CFG"
  grep -v "^$1=" "$CFG" > "$t" 2>/dev/null
  printf '%s=%s\n' "$1" "$2" >> "$t"
  mv -f "$t" "$CFG"
  wunlock
}

c_set() {
  local k="$1" v="$2"
  case " $CFG_KEYS " in *" $k "*) ;; *) echo "ERR key tidak dikenal: $k"; return 1 ;; esac
  cfg_valid "$k" "$v" || { echo "ERR nilai tidak valid: $k=$v"; return 1; }
  cfg_write "$k" "$v"
  log CFG "$k=$v"
  cfg_load
  case "$k" in
    hwui_renderer) apply_global_render ;;
    auto_mode)
      if [ "$v" = 1 ]; then daemon_start >/dev/null
      elif [ ! -f "$SESSION" ] && [ "$C_daily_maint" != 1 ]; then daemon_stop >/dev/null; fi ;;
    daily_maint)
      if [ "$v" = 1 ]; then daemon_start >/dev/null
      elif [ ! -f "$SESSION" ] && [ "$C_auto_mode" != 1 ]; then daemon_stop >/dev/null; fi ;;
    daily_refresh|daily_anim|daily_press|daily_phantom) rm -f "$STATE/daily_preset"; apply_daily ;;
  esac
  echo "OK $k=$v"
}

# ---------- 4. Profil game ----------------------------------------------------
# games.conf : pkg|driver|gmode|downscale|fps|hwui
game_line() {
  [ -f "$GAMES" ] || return 1
  local l
  while IFS= read -r l || [ -n "$l" ]; do
    case "$l" in "$1|"*) printf '%s\n' "$l"; return 0 ;; esac
  done < "$GAMES"
  return 1
}
is_game() { game_line "$1" >/dev/null; }

game_parse() {
  IFS='|' read -r G_pkg G_driver G_gmode G_down G_fps G_hwui <<EOF
$1
EOF
  : "${G_driver:=default}" "${G_gmode:=default}" "${G_fps:=off}" "${G_hwui:=global}"; G_down=off
}

device_max_fps() {
  local r max=60
  r=$(cap rates)
  [ -z "$r" ] && r="60"
  for x in $(printf '%s' "$r" | tr ',' ' '); do
    is_int "$x" && [ "$x" -gt "$max" ] && max="$x"
  done
  echo "$max"
}

game_field_valid() {
  case "$1" in
    driver)    case "$2" in default|angle|native|game|prerelease) return 0 ;; esac ;;
    gmode)     case "$2" in default|standard|performance|battery) return 0 ;; esac ;;
    downscale) case "$2" in off) return 0 ;; esac ;;
    fps)
      case "$2" in
        off) return 0 ;;
        30|40|45|50|60|72|90|96|120|144|165)
          [ "$2" -le "$(device_max_fps)" ] && return 0 ;;
      esac ;;
    hwui)      case "$2" in global|default|skiagl|skiavk) return 0 ;; esac ;;
  esac
  return 1
}

games_write_line() {  # pkg newline-or-empty(hapus)  (panggil di dalam wlock)
  local l t="$GAMES.tmp.$$" found=0
  touch "$GAMES"
  : > "$t"
  while IFS= read -r l || [ -n "$l" ]; do
    [ -z "$l" ] && continue
    case "$l" in "$1|"*) found=1; [ -n "$2" ] && printf '%s\n' "$2" >> "$t" ;;
      *) printf '%s\n' "$l" >> "$t" ;; esac
  done < "$GAMES"
  [ "$found" = 0 ] && [ -n "$2" ] && printf '%s\n' "$2" >> "$t"
  mv -f "$t" "$GAMES"
}

c_game_add() {
  local p n=0
  wlock
  for p in "$@"; do
    is_pkg "$p" || { echo "ERR paket tidak valid: $p"; continue; }
    is_game "$p" && continue
    printf '%s|default|default|off|off|global\n' "$p" >> "$GAMES"
    n=$((n + 1)); log GAME "tambah $p"
  done
  wunlock
  echo "OK $n game ditambahkan"
}

c_game_del() {
  local p="$1" line
  line=$(game_line "$p") || { echo "OK"; return 0; }
  game_parse "$line"
  wlock; games_write_line "$p" ""; wunlock
  [ "$G_driver" != default ] && apply_driver "$p" default >/dev/null
  [ "$G_gmode" != default ] && apply_gamemode "$p" default off off >/dev/null
  log GAME "hapus $p (profil direset)"
  echo "OK game dihapus"
}

c_game_set() {   # pkg field value
  local p="$1" f="$2" v="$3" line
  is_pkg "$p" || { echo "ERR paket tidak valid"; return 1; }
  game_field_valid "$f" "$v" || { echo "ERR nilai tidak valid: $f=$v"; return 1; }
  wlock    # baca-ubah-tulis atomik: 2 perubahan cepat tidak saling menimpa
  line=$(game_line "$p") || line="$p|default|default|off|off|global"
  game_parse "$line"; G_pkg="$p"
  case "$f" in
    driver) G_driver=$v ;; gmode) G_gmode=$v ;; downscale) G_down=$v ;; fps) G_fps=$v ;; hwui) G_hwui=$v ;;
  esac
  games_write_line "$p" "$G_pkg|$G_driver|$G_gmode|$G_down|$G_fps|$G_hwui"
  wunlock
  log GAME "$p: $f=$v"
  G_down=off; rm -f "$STATE/has_down.$p"
  case "$f" in
    driver) apply_driver "$p" "$G_driver" ;;
    gmode|downscale|fps)
      if [ "$(session_get game)" = "$p" ] && [ "$(fg_pkg)" = "$p" ]; then
        FORCE_APPLY_NOW=1 apply_gamemode "$p" "$G_gmode" "$G_down" "$G_fps"
      else
        apply_gamemode "$p" "$G_gmode" "$G_down" "$G_fps"
      fi ;;
    hwui) echo "NOTE Renderer per game diterapkan saat game dibuka lewat tombol Main." ;;
  esac
  echo "OK $f=$v"
}

# ---------- 5. Rendering & driver --------------------------------------------
apply_global_render() {   # [quiet]
  cfg_load
  local cur; cur=$(getprop debug.hwui.renderer)
  # Saat sesi dengan renderer per-game aktif, prop milik sesi: cukup catat nilai global baru
  if [ "$1" != quiet ] && [ -f "$SESSION" ] && [ -f "$TWEAKS" ] && grep -q '^prop|debug.hwui.renderer|' "$TWEAKS"; then
    log RENDER "global=${C_hwui_renderer} (diterapkan setelah sesi game selesai)"
    echo "NOTE Renderer per game sedang aktif; renderer global diterapkan setelah sesi selesai."
    return 0
  fi
  case "$C_hwui_renderer" in
    default)
      [ -n "$cur" ] && setprop debug.hwui.renderer ""
      setprop debug.renderengine.backend "" 2>/dev/null ;;
    skiavk)
      [ "$cur" != "skiavk" ] && setprop debug.hwui.renderer "skiavk"
      setprop debug.renderengine.backend "skiavkthreaded" 2>/dev/null ;;
    skiagl)
      [ "$cur" != "skiagl" ] && setprop debug.hwui.renderer "skiagl"
      setprop debug.renderengine.backend "skiaglthreaded" 2>/dev/null ;;
    *)
      [ "$cur" != "$C_hwui_renderer" ] && setprop debug.hwui.renderer "$C_hwui_renderer" ;;
  esac
  local want=""
  [ "$C_hwui_renderer" != default ] && want="$C_hwui_renderer"
  if [ "$(getprop debug.hwui.renderer)" != "$want" ]; then
    log WARN "setprop debug.hwui.renderer dibatasi ROM/SELinux (gunakan Driver ANGLE per-game untuk ubah backend grafis game)"
    echo "NOTE ROM membatasi ubah renderer HWUI global; gunakan Driver ANGLE di profil game."
    return 0
  fi
  [ "$1" = quiet ] || log RENDER "debug.hwui.renderer=${C_hwui_renderer} (berlaku utk app yg dibuka setelah ini)"
  return 0
}

list_has() { case ",$1," in *",$2,"*) return 0 ;; esac; return 1; }
list_del_item() {
  local out="" i o=$IFS
  IFS=','; for i in $1; do [ -n "$i" ] && [ "$i" != "$2" ] && out="${out:+$out,}$i"; done; IFS=$o
  printf '%s' "$out"
}
gl_add() {
  local cur; cur=$(sget global "$1")
  list_has "$cur" "$2" && return 0
  settings put global "$1" "${cur:+$cur,}$2" >/dev/null 2>&1
}
gl_del() {
  local cur new; cur=$(sget global "$1")
  list_has "$cur" "$2" || return 0
  new=$(list_del_item "$cur" "$2")
  if [ -z "$new" ]; then settings delete global "$1" >/dev/null 2>&1
  else settings put global "$1" "$new" >/dev/null 2>&1; fi
}

# ANGLE memakai 2 list paralel: pkgs & values
angle_set() {   # pkg value(angle|native|""=hapus)
  local P V np="" nv="" rest p v o=$IFS
  P=$(sget global angle_gl_driver_selection_pkgs)
  V=$(sget global angle_gl_driver_selection_values)
  rest="$V"
  IFS=','
  for p in $P; do
    v="${rest%%,*}"
    case "$rest" in *,*) rest="${rest#*,}" ;; *) rest="" ;; esac
    [ -z "$p" ] && continue
    [ "$p" = "$1" ] && continue
    np="${np:+$np,}$p"; nv="${nv:+$nv,}${v:-default}"
  done
  IFS=$o
  [ -n "$2" ] && { np="${np:+$np,}$1"; nv="${nv:+$nv,}$2"; }
  [ "$np" = "$P" ] && [ "$nv" = "$V" ] && return 0
  if [ -z "$np" ]; then
    settings delete global angle_gl_driver_selection_pkgs >/dev/null 2>&1
    settings delete global angle_gl_driver_selection_values >/dev/null 2>&1
  else
    settings put global angle_gl_driver_selection_pkgs "$np" >/dev/null 2>&1
    settings put global angle_gl_driver_selection_values "$nv" >/dev/null 2>&1
  fi
}

apply_driver() {   # pkg driver
  local p="$1" d="$2"
  if [ "$SDK" -lt 29 ]; then
    [ "$d" != default ] && echo "NOTE Pemilihan driver grafis butuh Android 10+."
    return 0
  fi
  gl_del "$K_PROD" "$p"; gl_del "$K_PRE" "$p"; gl_del "$K_OUT" "$p"
  case "$d" in
    angle)      angle_set "$p" angle ;;
    native)     angle_set "$p" native; gl_add "$K_OUT" "$p" ;;
    game)       angle_set "$p" ""; gl_add "$K_PROD" "$p"
                [ -z "$(getprop ro.gfx.driver.0)" ] && echo "NOTE Device ini tidak mengumumkan Game Driver (ro.gfx.driver.0 kosong) - efek mungkin tidak ada." ;;
    prerelease) angle_set "$p" ""; gl_add "$K_PRE" "$p"
                [ -z "$(getprop ro.gfx.driver.1)" ] && echo "NOTE Device ini tidak mengumumkan Prerelease Driver (ro.gfx.driver.1 kosong)." ;;
    *)          angle_set "$p" "" ;;
  esac
  log DRIVER "$p -> $d"
  echo "NOTE Driver berlaku setelah game ditutup penuh lalu dibuka ulang."
}

wm_hard_reset() {
  local orig_sz orig_dpi
  wm size reset >/dev/null 2>&1
  wm density reset >/dev/null 2>&1
  am display-size reset >/dev/null 2>&1
  am display-density reset >/dev/null 2>&1
  settings delete global display_size_forced >/dev/null 2>&1
  settings delete secure display_density_forced >/dev/null 2>&1
  # Verifikasi apakah Override size/density masih menempel (bug umum di beberapa ROM Vivo/Funtouch)
  if wm size 2>/dev/null | grep -q 'Override size:'; then
    orig_sz=$(wm size 2>/dev/null | grep -E 'Physical size:' | head -n1 | grep -oE '[0-9]+x[0-9]+')
    [ -z "$orig_sz" ] && [ -s "$STATE/wm.orig" ] && orig_sz=$(cut -d'|' -f1 "$STATE/wm.orig" 2>/dev/null)
    [ -n "$orig_sz" ] && wm size "$orig_sz" >/dev/null 2>&1
    wm size reset >/dev/null 2>&1
  fi
  if wm density 2>/dev/null | grep -q 'Override density:'; then
    orig_dpi=$(wm density 2>/dev/null | grep -E 'Physical density:' | head -n1 | grep -oE '[0-9]+')
    [ -z "$orig_dpi" ] && [ -s "$STATE/wm.orig" ] && orig_dpi=$(cut -d'|' -f2 "$STATE/wm.orig" 2>/dev/null)
    [ -n "$orig_dpi" ] && wm density "$orig_dpi" >/dev/null 2>&1
    wm density reset >/dev/null 2>&1
  fi
  rm -f "$STATE/wm.scaled" "$STATE/wm.orig"
}

reset_launcher_grid() {
  wm_hard_reset
  # Bersihkan potensi override tampilan status bar / immersive / font scale tanpa mematikan SystemUI atau Launcher
  settings delete global policy_control >/dev/null 2>&1
  settings delete system sysui_tuner_version >/dev/null 2>&1
}

# Safe Per-App Resolution & Display Guard (Zero Global wm size / wm density Override)
apply_legacy_render() {   # scale (off|0.5..0.9) [pkg]
  local ds="$1" p="${2:-$(session_get game)}"
  wm_hard_reset
  if [ -z "$ds" ] || [ "$ds" = off ] || [ "$ds" = "1" ] || [ "$ds" = "1.0" ]; then
    restore_legacy_render "$p"
    return 0
  fi
  if [ -n "$p" ] && [ "$p" != global ]; then
    [ "$SDK" -ge 31 ] && device_config put game_overlay "$p" "mode=2,downscaleFactor=${ds}:mode=3,downscaleFactor=${ds}" >/dev/null 2>&1
    [ "$SDK" -ge 33 ] && cmd game set --mode performance --downscale "$ds" "$p" >/dev/null 2>&1
    log RENDER "per-app downscale=${ds} diterapkan untuk $p (tanpa ubah resolusi launcher)"
  fi
}

restore_legacy_render() {
  local p="${1:-}"
  wm_hard_reset
  if [ -n "$p" ] && [ "$p" != global ]; then
    [ "$SDK" -ge 31 ] && device_config delete game_overlay "$p" >/dev/null 2>&1
    [ "$SDK" -ge 33 ] && cmd game reset "$p" >/dev/null 2>&1
  fi
}

sync_game_resolution() {
  wm_hard_reset
}

apply_fps_lock_props() {   # target_fps (off|30..144)
  local fps="$1"
  if [ -z "$fps" ] || [ "$fps" = off ] || [ "$fps" = 0 ]; then
    return 0
  fi
  tw_setting system peak_refresh_rate "$fps"
  tw_setting system min_refresh_rate "$fps"
  tw_setting system user_refresh_rate "$fps"
  tw_setting secure user_refresh_rate "$fps"
  log FPS "kunci refresh rate layar -> ${fps} Hz"
}

apply_gamemode() {   # pkg gmode downscale fps
  local p="$1" m="$2" ds="off" fps="$4" args out cur ok_native=0
  cur=$(session_get game)
  if [ "$SDK" -lt 31 ]; then
    # Android di bawah 12: terapkan HANYA jika game aktif di foreground (tidak mengubah tampilan luar game)
    if [ "$cur" = "$p" ] || [ -n "${FORCE_APPLY_NOW:-}" ]; then
      if [ "$ds" != off ] && [ "$(fg_pkg)" = "$p" ]; then
        apply_legacy_render "$ds" "$p"
      else
        restore_legacy_render
      fi
      if [ "$fps" != off ] && [ "$m" != default ]; then
        apply_fps_lock_props "$fps"
      fi
    fi
    log GMODE "$p (SDK $SDK per-game) mode=$m downscale=$ds fps=$fps"
    return 0
  fi
  case "$m" in
    default)
      [ "$SDK" -ge 33 ] && cmd game reset "$p" >/dev/null 2>&1
      device_config delete game_overlay "$p" >/dev/null 2>&1
      cmd game mode standard "$p" >/dev/null 2>&1
      rm -f "$STATE/native_ds.$p"
      restore_legacy_render ;;
    standard)
      cmd game mode standard "$p" >/dev/null 2>&1
      device_config delete game_overlay "$p" >/dev/null 2>&1
      rm -f "$STATE/native_ds.$p"
      restore_legacy_render ;;
    performance|battery)
      # 1. Coba Native Per-App Game Overlay & cmd game (Android 12+) - khusus merender permukaan game saja
      if [ "$ds" != off ] || [ "$fps" != off ]; then
        local ov=""
        [ "$ds" != off ] && ov="mode=2,downscaleFactor=${ds}:mode=3,downscaleFactor=${ds}"
        if [ "$fps" != off ]; then
          [ -n "$ov" ] && ov="mode=2,downscaleFactor=${ds},fps=${fps}:mode=3,downscaleFactor=${ds},fps=${fps}" || ov="mode=2,fps=${fps}:mode=3,fps=${fps}"
        fi
        if [ -n "$ov" ]; then
          out=$(device_config put game_overlay "$p" "$ov" 2>&1)
          case "$out" in *rror*|*xception*|*enied*) ;; *) [ "$ds" != off ] && ok_native=1 ;; esac
        fi
      fi
      if [ "$SDK" -ge 33 ] && { [ "$ds" != off ] || [ "$fps" != off ]; }; then
        args="--mode $m"
        [ "$ds" != off ] && args="$args --downscale $ds"
        [ "$fps" != off ] && args="$args --fps $fps"
        # shellcheck disable=SC2086
        out=$(cmd game set $args "$p" 2>&1)
        case "$out" in
          *rror*|*xception*|*nknown*|*not*supported*)
            log GMODE "$p native set ditolak -> fallback per-game wm: $out"
            ok_native=0 ;;
          *)
            ok_native=1 ;;
        esac
      fi
      out=$(cmd game mode "$m" "$p" 2>&1)
      case "$out" in *rror*|*xception*|*nknown*|*not*) ok_native=0; log GMODE "$p mode ditolak OEM -> pakai per-game fallback" ;; esac
      if [ "$ok_native" = 1 ] && [ "$ds" != off ]; then
        printf '1
' > "$STATE/native_ds.$p"
        restore_legacy_render
      else
        rm -f "$STATE/native_ds.$p"
        # 2. Fallback Android 12 / OEM tertutup: ubah wm size HANYA saat game sedang tampil di layar (foreground)
        if [ "$cur" = "$p" ] || [ -n "${FORCE_APPLY_NOW:-}" ]; then
          if [ "$ds" != off ] && [ "$(fg_pkg)" = "$p" ]; then
            apply_legacy_render "$ds" "$p"
          else
            restore_legacy_render
          fi
          [ "$fps" != off ] && apply_fps_lock_props "$fps"
        fi
      fi ;;
  esac
  log GMODE "$p mode=$m downscale=$ds fps=$fps (native=$ok_native)"
}

# ---------- 6. Lock -----------------------------------------------------------
lock() {
  local i=0 lp
  while ! mkdir "$LOCKD" 2>/dev/null; do
    lp=$(cat "$LOCKD/pid" 2>/dev/null)
    if [ -n "$lp" ] && ! kill -0 "$lp" 2>/dev/null; then rm -rf "$LOCKD"; continue; fi
    i=$((i + 1))
    [ "$i" -ge 150 ] && { log WARN "lock timeout (pemegang: ${lp:-?})"; return 1; }
    sleep 0.2
  done
  echo $$ > "$LOCKD/pid"; LOCKED=1
}
unlock() { [ "$LOCKED" = 1 ] && rm -rf "$LOCKD"; LOCKED=0; }

# ---------- 7. Deteksi proses & foreground -----------------------------------
running_procs() {
  if [ -x "$PS_BIN" ]; then "$PS_BIN" -A -o NAME 2>/dev/null
  else ps -o args 2>/dev/null | cut -d' ' -f1; fi | grep -E "$PROC_RE" | sort -u
}
running_pkgs() { running_procs | sed 's/:.*//' | sort -u; }

pkg_running() {
  if [ -x "$PIDOF_BIN" ]; then "$PIDOF_BIN" "$1" >/dev/null 2>&1; return $?; fi
  running_pkgs | grep -qxF "$1"
}

fg_pkg() {
  local l p
  l=$(dumpsys activity activities 2>/dev/null | grep -m1 -E 'topResumedActivity=|mResumedActivity:|ResumedActivity:')
  [ -z "$l" ] && l=$(dumpsys window displays 2>/dev/null | grep -m1 -E 'mCurrentFocus=|mFocusedApp=')
  [ -z "$l" ] && l=$(dumpsys window 2>/dev/null | grep -m1 -E 'mCurrentFocus=|mFocusedApp=')
  p=$(printf '%s\n' "$l" | grep -oE '[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+/' | head -n1 | tr -d '/')
  [ -n "$p" ] && { printf '%s' "$p"; return 0; }
  dumpsys activity recents 2>/dev/null | grep -m1 'Recent #0' | grep -oE '[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+' | head -n1
}

# Deteksi apakah panel notifikasi / Quick Settings / slider volume / overlay sistem sedang terbuka di atas game
sysui_overlay_open() {
  local w
  w=$(dumpsys window windows 2>/dev/null | grep -m4 -E 'mCurrentFocus=|mFocusedWindow=|NotificationShade|VolumeDialog|ControlCenter|QuickSettings')
  case "$w" in
    *NotificationShade*|*VolumeDialog*|*StatusBarExpanded*|*QuickSettings*|*ControlCenter*|*GlobalActions*|*com.android.systemui/*)
      return 0 ;;
  esac
  return 1
}

screen_on() {
  local s; s=$(dumpsys power 2>/dev/null | grep -m1 -E 'mWakefulness=|Display Power: state=')
  case "$s" in *Asleep*|*Dozing*|*state=OFF*|*state=DOZE*) return 1 ;; esac
  return 0
}

# ---------- 8. Kapabilitas device --------------------------------------------
caps_refresh() {
  local gpu vk=0 angle=0 gd=0 pre=0 cg=0 gs=0 fz=0 fp=0 rates uid soc
  gpu=$(dumpsys SurfaceFlinger 2>/dev/null | grep -m1 -E '^GLES:' | sed 's/^GLES: *//')
  { [ -n "$(getprop ro.hardware.vulkan)" ] || ls /vendor/lib64/hw/vulkan.* /vendor/lib/hw/vulkan.* >/dev/null 2>&1; } && vk=1
  if [ "$SDK" -ge 29 ]; then
    { [ "$(getprop ro.gfx.angle.supported)" = true ] || [ -f /system/lib64/libEGL_angle.so ] \
      || [ -n "$(cmd package path com.android.angle 2>/dev/null)$(cmd package path com.google.android.angle 2>/dev/null)" ]; } && angle=1
  fi
  [ -n "$(getprop ro.gfx.driver.0)" ] && gd=1
  [ -n "$(getprop ro.gfx.driver.1)" ] && pre=1
  if [ "$SDK" -ge 31 ] && cmd -l 2>/dev/null | grep -qx game; then cg=1; [ "$SDK" -ge 33 ] && gs=1; fi
  if [ "$SDK" -ge 34 ] && [ "$(sget global cached_apps_freezer)" != disabled ]; then
    case "$(am freeze 2>&1)" in *nknown*command*|*nknown*freeze*) ;; *) fz=1 ;; esac
  fi
  cmd power 2>&1 | grep -q 'set-fixed-performance-mode-enabled' && fp=1
  rates=$(dumpsys display 2>/dev/null | grep -oE '(fps|refreshRate|supportedRefreshRates)=[^\n]+' | grep -oE '[0-9]+(\.[0-9]+)?' | awk '{printf "%d\n", $1 + 0.5}' | awk '$1 >= 30 && $1 <= 240' | sort -un | tr '\n' ',' | sed 's/,$//')
  [ -z "$rates" ] && rates="60" 
  soc=$(getprop ro.soc.model); [ -z "$soc" ] && soc=$(getprop ro.board.platform)
  uid=$(id -u 2>/dev/null)
  {
    echo "sdk=$SDK"
    echo "release=$(getprop ro.build.version.release)"
    echo "model=$(getprop ro.product.manufacturer) $(getprop ro.product.model)"
    echo "soc=$soc"
    echo "gpu=$gpu"
    echo "vulkan=$vk"; echo "angle=$angle"; echo "game_driver=$gd"; echo "prerelease_driver=$pre"
    echo "cmd_game=$cg"; echo "game_set=$gs"; echo "freezer=$fz"; echo "fixed_perf=$fp"
    echo "suspend=$([ "$SDK" -ge 28 ] && echo 1 || echo 0)"
    echo "rates=$rates"
    echo "uid=$uid"
  } > "$CAPS"
}
cap() { grep -m1 "^$1=" "$CAPS" 2>/dev/null | cut -d= -f2-; }

# ---------- 9. Daftar terlindungi & target freeze ----------------------------
build_protected() {   # game outprefix
  local g="$1" out="$2" r h
  cfg_load
  {
    echo "$g|game"
    for h in $CORE_PROTECT; do echo "$h|inti"; done
    [ -f "$WL" ] && sed -e '/^$/d' -e 's/$/|whitelist/' "$WL"
    h=$(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME 2>/dev/null | tail -n1)
    echo "${h%%/*}|launcher"
    if [ "$SDK" -ge 29 ]; then
      for r in HOME DIALER SMS ASSISTANT; do
        cmd role get-role-holders "android.app.role.$r" 2>/dev/null | tr ';,' '\n\n' | sed "s/\$/|role-$r/"
      done
    fi
    { sget secure enabled_input_methods; echo; sget secure default_input_method; echo; } | tr ':' '\n' | cut -d/ -f1 | sed 's/$/|keyboard/'
    sget secure enabled_accessibility_services | tr ':' '\n' | cut -d/ -f1 | sed 's/$/|aksesibilitas/'
    [ "$C_protect_listeners" = 1 ] && sget secure enabled_notification_listeners | tr ':' '\n' | cut -d/ -f1 | sed 's/$/|listener-notif/'
    sget secure autofill_service | cut -d/ -f1 | sed 's/$/|autofill/'
    sget secure always_on_vpn_app | sed 's/$/|vpn/'
    dumpsys device_policy 2>/dev/null | grep -oE 'admin=ComponentInfo\{[^/}]+' | sed 's/.*{//; s/$/|admin-device/'
    dumpsys wallpaper 2>/dev/null | grep -m1 -oE 'mWallpaperComponent=ComponentInfo\{[^/}]+' | sed 's/.*{//; s/$/|wallpaper-live/'
    cmd package list packages 2>/dev/null | sed 's/^package://' | tr -d '\r' | grep -E '^(com\.vivo\.|com\.bbk\.|com\.iqoo\.|com\.android\.systemui)' | sed 's/$/|sistem-oem/'
  } 2>/dev/null | grep -E '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+\|' | awk -F'|' '!s[$1]++' > "$out.protected" 
  cut -d'|' -f1 "$out.protected" > "$out.protected.pkgs"
}

build_targets() {   # mode outprefix
  cmd package list packages -3 2>/dev/null | sed 's/^package://' | tr -d '\r' | grep -E "$PKG_RE" | sort -u > "$2.user"
  grep -vxF -f "$2.protected.pkgs" "$2.user" > "$2.targets"
  if [ "$1" = disable ]; then
    # jangan sentuh app yang memang sudah dinonaktifkan user sebelumnya
    cmd package list packages -3 -d 2>/dev/null | sed 's/^package://' | tr -d '\r' | grep -E "$PKG_RE" > "$2.predisabled"
    [ -s "$2.predisabled" ] && { grep -vxF -f "$2.predisabled" "$2.targets" > "$2.t2"; mv -f "$2.t2" "$2.targets"; }
  fi
  return 0
}

# ---------- 10. Freeze engine ------------------------------------------------
freeze_soft() {   # pkg running(0/1)
  local prev
  prev=$(cmd appops get "$1" RUN_ANY_IN_BACKGROUND 2>/dev/null | sed -n 's/^RUN_ANY_IN_BACKGROUND: \([a-z]*\).*/\1/p' | head -n1)
  [ -z "$prev" ] && prev=default
  cmd appops set "$1" RUN_ANY_IN_BACKGROUND ignore >/dev/null 2>&1
  cmd appops set "$1" RUN_IN_BACKGROUND ignore >/dev/null 2>&1
  am set-inactive "$1" true >/dev/null 2>&1
  am set-standby-bucket "$1" restricted >/dev/null 2>&1
  cmd activity make-uid-idle --user 0 "$1" >/dev/null 2>&1
  am force-stop "$1" >/dev/null 2>&1
  printf '%s|soft|%s\n' "$1" "$prev" >> "$FROZEN"
}

freeze_one() {   # pkg mode running(0/1)
  local p="$1" m="$2" r="$3" out ok=0 proc
  case "$m" in
    soft) freeze_soft "$p" "$r"; return 0 ;;
    freezer)
      if [ "$r" = 1 ]; then
        while IFS= read -r proc; do
          case "$proc" in
            "$p"|"$p":*)
              out=$(am freeze --sticky "$proc" 2>&1)
              case "$out" in *Freezing*) printf '%s|freezer|\n' "$proc" >> "$FROZEN"; ok=1 ;; esac ;;
          esac
        done < "$STATE/procs"
      fi
      [ "$ok" = 1 ] && return 0
      freeze_soft "$p" "$r"; return 0 ;;
    suspend)
      [ "$r" = 1 ] && am force-stop "$p" >/dev/null 2>&1
      out=$(cmd package suspend --user 0 "$p" 2>&1)
      case "$out" in *"state: true"*|*"suspended state: true"*)
        printf '%s|suspend|\n' "$p" >> "$FROZEN"; return 0 ;; esac
      log WARN "suspend $p gagal: $(printf '%s' "$out" | head -n1) -> fallback soft"
      freeze_soft "$p" 0; return 0 ;;
    disable)
      out=$(cmd package disable-user --user 0 "$p" 2>&1)
      case "$out" in *"disabled-user"*|*"new state: disabled"*)
        am force-stop "$p" >/dev/null 2>&1
        printf '%s|disable|\n' "$p" >> "$FROZEN"; return 0 ;; esac
      out=$(pm disable-user --user 0 "$p" 2>&1)
      case "$out" in *"disabled-user"*|*"new state: disabled"*)
        am force-stop "$p" >/dev/null 2>&1
        printf '%s|disable|\n' "$p" >> "$FROZEN"; return 0 ;; esac
      log WARN "disable $p ditolak ROM ($(printf '%s' "$out" | head -n1)) -> fallback soft"
      freeze_soft "$p" "$r"; return 0 ;;
  esac
  return 1
}

# fase: fast = target yg sedang berjalan | deep = semua target (scope=all) | watch = watchdog
freeze_phase() {
  local phase="$1" mode n=0 p r
  cfg_load
  [ "$C_freeze_enabled" = 1 ] || { echo 0; return 0; }
  [ -f "$SESSION" ] || { echo 0; return 0; }
  [ -s "$STATE/sess.targets" ] || { echo 0; return 0; }
  mode=$(session_get mode)
  running_procs > "$STATE/procs"
  sed 's/:.*//' "$STATE/procs" | sort -u > "$STATE/running"
  touch "$FROZEN"
  cut -d'|' -f1 "$FROZEN" | sed 's/:.*//' | sort -u > "$STATE/done"
  case "$phase" in
    fast|watch) grep -xF -f "$STATE/running" "$STATE/sess.targets" > "$STATE/work" 2>/dev/null ;;
    deep)
      { [ "$C_freeze_scope" = all ] && [ "$mode" != freezer ]; } || { echo 0; return 0; }
      cp -f "$STATE/sess.targets" "$STATE/work" ;;
  esac
  [ -s "$STATE/work" ] || { echo 0; return 0; }
  while IFS= read -r p || [ -n "$p" ]; do
    [ -z "$p" ] && continue
    grep -qxF "$p" "$STATE/running" && r=1 || r=0
    if grep -qxF "$p" "$STATE/done"; then
      # sudah dibekukan tapi hidup lagi -> hentikan ulang (kecuali freezer: proses sticky beku)
      [ "$phase" = watch ] && [ "$r" = 1 ] && [ "$mode" != freezer ] && am force-stop "$p" >/dev/null 2>&1
      continue
    fi
    freeze_one "$p" "$mode" "$r" && n=$((n + 1))
  done < "$STATE/work"
  [ "$n" -gt 0 ] && log FREEZE "fase $phase: $n app dibekukan (mode $mode)"
  echo "$n"
}

unfreeze_all() {
  local n=0 p m x
  [ -s "$FROZEN" ] || { rm -f "$FROZEN"; echo 0; return 0; }
  while IFS='|' read -r p m x || [ -n "$p" ]; do
    is_proc "$p" || continue
    case "$m" in
      soft)    cmd appops set "${p%%:*}" RUN_ANY_IN_BACKGROUND "${x:-default}" >/dev/null 2>&1
               cmd appops set "${p%%:*}" RUN_IN_BACKGROUND "${x:-default}" >/dev/null 2>&1
               am set-inactive "${p%%:*}" false >/dev/null 2>&1
               am set-standby-bucket "${p%%:*}" working_set >/dev/null 2>&1 ;;
      freezer) am unfreeze "$p" >/dev/null 2>&1 ;;
      suspend) cmd package unsuspend --user 0 "$p" >/dev/null 2>&1 ;;
      disable) cmd package enable --user 0 "$p" >/dev/null 2>&1 ;;
      *) continue ;;
    esac
    n=$((n + 1))
  done < "$FROZEN"
  rm -f "$FROZEN"
  log RESTORE "$n entri dipulihkan"
  echo "$n"
}


# ---------- 10b. RAM & CPU Focus Engine (Low/Mid-Range Android Optimizer) -------
RAMB="$STATE/ram.bak"

ram_avail_mb() {
  awk '/^MemAvailable:/{printf "%d", int($2/1024); exit}' /proc/meminfo 2>/dev/null || echo 0
}

ram_total_mb() {
  awk '/^MemTotal:/{printf "%d", int($2/1024); exit}' /proc/meminfo 2>/dev/null || echo 0
}

ram_focus_apply() {   # game_pkg
  local g="$1" before after gained p prev_b
  before=$(ram_avail_mb)
  : > "$RAMB"

  # 1. Prioritaskan game terpilih di CPU/Scheduler & Standby Bucket Active (bebas dari pembatasan background)
  if [ -n "$g" ]; then
    am set-inactive "$g" false >/dev/null 2>&1
    am set-standby-bucket "$g" active >/dev/null 2>&1
    dumpsys deviceidle whitelist +"$g" >/dev/null 2>&1
    # Boost prioritas proses game jika renice diizinkan shell/root
    for pid in $(pidof "$g" 2>/dev/null); do
      renice -n -10 -p "$pid" >/dev/null 2>&1
      ionice -c 1 -n 0 -p "$pid" >/dev/null 2>&1
    done
  fi

  # 2. Paksa aplikasi background melepas cache RAM (trim-memory COMPLETE) & tahan wake-up CPU (bucket rare)
  if [ -s "$STATE/sess.targets" ]; then
    while IFS= read -r p || [ -n "$p" ]; do
      [ -z "$p" ] && continue
      if pkg_running "$p"; then
        am send-trim-memory "$p" COMPLETE >/dev/null 2>&1
        # Kompresi memori proses background (ActivityManager compact, Android 10+)
        cmd activity compact some "$p" >/dev/null 2>&1
      fi
      prev_b=$(am get-standby-bucket "$p" 2>/dev/null | tr -d ' \t\r\n')
      case "$prev_b" in
        5|10|20|30|40|45|50)
          printf '%s|%s\n' "$p" "$prev_b" >> "$RAMB"
          am set-standby-bucket "$p" rare >/dev/null 2>&1
          ;;
      esac
    done < "$STATE/sess.targets"
  fi

  # 3. Bersihkan cache memori sistem non-esensial
  am kill-all >/dev/null 2>&1
  cmd activity release-memory >/dev/null 2>&1

  after=$(ram_avail_mb)
  gained=$((after - before))
  [ "$gained" -lt 0 ] && gained=0
  printf '%s|%s|%s\n' "$before" "$after" "$gained" > "$STATE/ram.stat"
  log RAM "fokus game $g: RAM tersedia ${before}MB -> ${after}MB (+${gained}MB dilepaskan)"
}

ram_focus_restore() {
  local p b n=0
  if [ -s "$RAMB" ]; then
    while IFS='|' read -r p b || [ -n "$p" ]; do
      [ -n "$p" ] && [ -n "$b" ] || continue
      am set-standby-bucket "$p" "$b" >/dev/null 2>&1
      n=$((n + 1))
    done < "$RAMB"
    rm -f "$RAMB"
  fi
  rm -f "$STATE/ram.stat"
  [ "$n" -gt 0 ] && log RAM "standby bucket $n aplikasi dipulihkan"
}

# ---------- 11. Tweak sesi (selalu dicatat & dipulihkan) ---------------------
tw_record() {   # type|a|b|prev - hanya catat nilai PERTAMA (asli)
  [ -f "$TWEAKS" ] && grep -q "^$1|$2|$3|" "$TWEAKS" && return 0
  printf '%s|%s|%s|%s\n' "$1" "$2" "$3" "$4" >> "$TWEAKS"
}
tw_setting() {  # ns key value
  local prev; prev=$(sget "$1" "$2")
  [ "$prev" = "$3" ] && return 0
  tw_record set "$1" "$2" "$prev"
  settings put "$1" "$2" "$3" >/dev/null 2>&1
}
tw_prop() {     # key value
  local prev; prev=$(getprop "$1")
  [ "$prev" = "$2" ] && return 0
  tw_record prop "$1" - "$prev"
  setprop "$1" "$2"
}

session_tweaks() {
  local out k z
  cfg_load
  [ "$C_kill_bg" = 1 ] && am kill-all >/dev/null 2>&1
  local eff_fps="$C_refresh_lock"
  [ -n "${G_fps:-}" ] && [ "${G_fps:-off}" != off ] && eff_fps="$G_fps"
  if [ "${eff_fps:-0}" != 0 ] && [ "${eff_fps:-off}" != off ]; then
    apply_fps_lock_props "$eff_fps"
  fi
  if [ "$C_anim_scale" != default ]; then
    for k in window_animation_scale transition_animation_scale animator_duration_scale; do
      tw_setting global "$k" "$C_anim_scale"
    done
  fi
  [ "$C_msaa" = 1 ] && tw_prop debug.egl.force_msaa true
  if [ "$C_hw_overlay_off" = 1 ]; then
    out=$(service call SurfaceFlinger 1008 i32 1 2>&1)
    case "$out" in *rror*|*enied*|*xception*) log WARN "HW overlay off ditolak: $out" ;; *) tw_record sf 1008 - 0 ;; esac
  fi
  if [ "$C_fixed_perf" = 1 ]; then
    cmd power set-fixed-performance-mode-enabled true >/dev/null 2>&1 && tw_record fixedperf - - false
  fi
  if [ "$C_no_battery_saver" = 1 ] && [ "$(sget global low_power)" = 1 ]; then
    cmd power set-mode 0 >/dev/null 2>&1 && tw_record saver - - 1
  fi
  if [ "$C_dnd" = 1 ]; then
    z=$(sget global zen_mode)
    if [ "${z:-0}" = 0 ]; then cmd notification set_dnd priority >/dev/null 2>&1 && tw_record dnd - - 0; fi
  fi
  # Gaming halus: popup heads-up sering memicu frame drop / membuat game minimize
  [ "$C_no_headsup" = 1 ] && tw_setting global heads_up_notifications_enabled 0
  if [ "$C_wifi_lowlat" = 1 ] && [ "$SDK" -ge 30 ]; then
    out=$(cmd wifi force-low-latency-mode enabled 2>&1)
    case "$out" in
      *rror*|*xception*|*nknown*|*nvalid*|*sage:*) log WARN "Wi-Fi low-latency ditolak ROM: $(printf '%s' "$out" | head -n1)" ;;
      *) tw_record wifilat - - disabled ;;
    esac
  fi
}

tw_restore() {
  local t a b prev n=0
  [ -s "$TWEAKS" ] || { rm -f "$TWEAKS"; return 0; }
  while IFS='|' read -r t a b prev || [ -n "$t" ]; do
    case "$t" in
      set)  if [ -z "$prev" ]; then settings delete "$a" "$b" >/dev/null 2>&1
            else settings put "$a" "$b" "$prev" >/dev/null 2>&1; fi ;;
      prop) if [ "$a" = debug.hwui.renderer ]; then apply_global_render quiet >/dev/null   # ikuti setelan global TERBARU
            else setprop "$a" "$prev"; fi ;;
      sf)   service call SurfaceFlinger 1008 i32 0 >/dev/null 2>&1 ;;
      fixedperf) cmd power set-fixed-performance-mode-enabled false >/dev/null 2>&1 ;;
      saver) cmd power set-mode 1 >/dev/null 2>&1 ;;
      dnd)  cmd notification set_dnd off >/dev/null 2>&1 ;;
      wifilat) cmd wifi force-low-latency-mode disabled >/dev/null 2>&1 ;;
      *) continue ;;
    esac
    n=$((n + 1))
  done < "$TWEAKS"
  rm -f "$TWEAKS"
  log RESTORE "$n tweak sesi dipulihkan"
}

# ---------- 11a. Gaming halus: baterai/suhu, Thermal Guard, FPS & jank monitor --------
batt_read() {   # -> B_lvl B_tmp(per 0.1C) B_chg B_plug
  local o sts
  o=$(dumpsys battery 2>/dev/null)
  B_lvl=$(printf '%s\n' "$o" | sed -n 's/^ *level: *\([0-9]*\).*/\1/p' | head -n1)
  B_tmp=$(printf '%s\n' "$o" | sed -n 's/^ *temperature: *\([0-9]*\).*/\1/p' | head -n1)
  sts=$(printf '%s\n' "$o" | sed -n 's/^ *status: *\([0-9]*\).*/\1/p' | head -n1)
  is_int "$B_lvl" || B_lvl=-1
  is_int "$B_tmp" || B_tmp=-1
  B_chg=0; [ "$sts" = 2 ] && B_chg=1
  B_plug=0; printf '%s\n' "$o" | grep -qE '(AC|USB|Wireless|Dock) powered: true' && B_plug=1
  return 0
}

eff_fps_for() {   # game -> kunci refresh efektif (angka | off | 0)
  local line e="$C_refresh_lock"
  if line=$(game_line "$1"); then
    game_parse "$line"
    [ "${G_fps:-off}" != off ] && e="$G_fps"
  fi
  printf '%s' "$e"
}

tw_revert() {   # ns key -> kembalikan satu setelan sesi ke nilai asli (catatan tetap ada)
  local l prev
  [ -s "$TWEAKS" ] || return 0
  l=$(grep -m1 "^set|$1|$2|" "$TWEAKS") || return 0
  prev="${l#set|$1|$2|}"
  if [ -z "$prev" ]; then settings delete "$1" "$2" >/dev/null 2>&1
  else settings put "$1" "$2" "$prev" >/dev/null 2>&1; fi
}

tguard_release() {   # game
  local eff; eff=$(eff_fps_for "$1")
  rm -f "$STATE/tguard"
  if [ "${eff:-off}" != off ] && [ "${eff:-0}" != 0 ]; then
    apply_fps_lock_props "$eff"
  else
    tw_revert system peak_refresh_rate; tw_revert system min_refresh_rate
    tw_revert system user_refresh_rate; tw_revert secure user_refresh_rate
  fi
}

thermal_guard_tick() {   # game  (dipanggil daemon ~tiap 15 dtk selama sesi)
  local g="$1" lim lo eff
  if [ "$C_thermal_guard" != 1 ]; then
    [ -f "$STATE/tguard" ] && tguard_release "$g"
    return 0
  fi
  batt_read
  [ "$B_tmp" -ge 0 ] || return 0
  lim=$((C_thermal_temp * 10)); lo=$((lim - 30))
  if [ ! -f "$STATE/tguard" ]; then
    [ "$B_tmp" -ge "$lim" ] || return 0
    [ "$(device_max_fps)" -gt 60 ] || return 0
    eff=$(eff_fps_for "$g")
    case "$eff" in ''|off|0) ;; *[!0-9]*) return 0 ;; *) [ "$eff" -gt 60 ] || return 0 ;; esac
    : > "$STATE/tguard"
    apply_fps_lock_props 60
    log THERMAL "suhu $((B_tmp / 10)).$((B_tmp % 10))C >= ${C_thermal_temp}C -> refresh dikunci 60 Hz agar FPS stabil"
    notify "Thermal Guard aktif" "Suhu $((B_tmp / 10))C - refresh dikunci 60 Hz supaya tidak patah-patah"
  elif [ "$B_tmp" -le "$lo" ]; then
    tguard_release "$g"
    log THERMAL "suhu turun ($((B_tmp / 10)).$((B_tmp % 10))C) -> refresh dikembalikan"
  fi
}

# ---- FPS & jank dari SurfaceFlinger --latency (data nyata, bukan perkiraan) ----
FPSL="$STATE/fps.live"; FPSS="$STATE/fps.samples"; FPSLAYER="$STATE/fps.layer"

fps_parse() {   # stdin: keluaran "--latency" -> fps|avg_ms|p99_ms|jank%|frames|period_ms
  awk 'NF==1 && NR==1 { per=$1/1e6; next }
    NF>=3 && $2>0 && $2<9e18 { n++; t[n]=$2 }
    END {
      if (n < 6) exit 1
      m=0; sum=0
      for (i=2;i<=n;i++) { d=(t[i]-t[i-1])/1e6; if (d>0 && d<2000) { m++; D[m]=d; S[m]=d; sum+=d } }
      if (m < 5 || sum <= 0) exit 1
      for (i=2;i<=m;i++) { v=S[i]; j=i-1; while (j>=1 && S[j]>v) { S[j+1]=S[j]; j-- } S[j+1]=v }
      med=S[int((m+1)/2)]
      k=int(m*0.99+0.9999); if (k<1) k=1; if (k>m) k=m
      jank=0; for (i=1;i<=m;i++) if (D[i] > med*1.5) jank++
      printf "%.1f|%.1f|%.1f|%.1f|%d|%.2f\n", 1000/(sum/m), sum/m, S[k], jank*100/m, n, per
    }'
}

sf_layers() {   # pkg -> kandidat layer (SurfaceView dulu), maks 3
  dumpsys SurfaceFlinger --list 2>/dev/null | tr -d '\r' | grep -F -- "$1" \
    | grep -v -E '^(Background for|Task=|Bounds for)' \
    | awk '/SurfaceView/ { a[++n]=$0; next } { b[++m]=$0 } END { for(i=1;i<=n;i++) print a[i]; for(i=1;i<=m;i++) print b[i] }' | head -n 3
}

fps_sample() {   # pkg -> fps|avg|p99|jank|frames|period|layer  (gagal = return 1)
  local pkg="$1" lay out cached best="" bn=0 n
  cached=$(cat "$FPSLAYER" 2>/dev/null)
  if [ -n "$cached" ]; then
    out=$(dumpsys SurfaceFlinger --latency "$cached" 2>/dev/null | tr -d '\r' | fps_parse)
    if [ -n "$out" ]; then printf '%s|%s\n' "$out" "$cached"; return 0; fi
  fi
  rm -f "$FPSLAYER"
  while IFS= read -r lay; do
    [ -n "$lay" ] || continue
    out=$(dumpsys SurfaceFlinger --latency "$lay" 2>/dev/null | tr -d '\r' | fps_parse)
    [ -n "$out" ] || continue
    n=$(printf '%s' "$out" | cut -d'|' -f5)
    is_int "$n" || continue
    if [ "$n" -gt "$bn" ]; then bn="$n"; best="$out"; printf '%s' "$lay" > "$FPSLAYER"; fi
  done <<EOF2
$(sf_layers "$pkg")
EOF2
  [ -n "$best" ] || return 1
  printf '%s|%s\n' "$best" "$(cat "$FPSLAYER" 2>/dev/null)"
}

fps_session_sample() {   # game
  local r
  r=$(fps_sample "$1") || return 0
  printf '%s|%s\n' "$(printf '%s' "$r" | cut -d'|' -f1-5)" "$(now)" > "$FPSL"
  printf '%s\n' "$(printf '%s' "$r" | cut -d'|' -f1-4)" >> "$FPSS"
  if [ "$(wc -l < "$FPSS" 2>/dev/null | tr -d ' ')" -gt 900 ]; then
    tail -n 600 "$FPSS" > "$FPSS.t" && mv -f "$FPSS.t" "$FPSS"
  fi
  return 0
}

fps_summary() {   # -> avg|low1|min|jank|n   (kosong bila sampel < 3)
  [ -s "$FPSS" ] || return 0
  awk -F'|' '{ n++; s+=$1; if (n==1 || $1<mn) mn=$1; p+=$3; j+=$4 }
    END { if (n<3) exit; low=(p>0)?1000/(p/n):0; printf "%.1f|%.1f|%.1f|%.1f|%d\n", s/n, low, mn, j/n, n }' "$FPSS"
}

c_fps() {   # [pkg] -> JSON ukur sekali
  local pkg="$1" r FPSLAYER="$STATE/fps.layer.once"
  [ -n "$pkg" ] || pkg=$(fg_pkg)
  if ! is_pkg "$pkg"; then echo '{"ok":false,"msg":"tidak ada app di layar"}'; return 0; fi
  rm -f "$FPSLAYER"
  if r=$(fps_sample "$pkg"); then
    IFS='|' read -r f1 f2 f3 f4 f5 f6 f7 <<EOF3
$r
EOF3
    printf '{"ok":true,"pkg":"%s","fps":%s,"avg_ms":%s,"p99_ms":%s,"jank":%s,"frames":%s,"period_ms":%s,"layer":"%s"}\n' \
      "$pkg" "$(numf "$f1")" "$(numf "$f2")" "$(numf "$f3")" "$(numf "$f4")" "$(numor0 "$f5")" "$(numf "$f6")" "$(jesc "$f7")"
  else
    printf '{"ok":false,"pkg":"%s","msg":"tidak ada frame terbaca (app tidak sedang menggambar / ROM membatasi dumpsys)"}\n' "$pkg"
  fi
  rm -f "$FPSLAYER"
  return 0
}

# ---------- 11c. Perawatan (cache, TRIM, dexopt) --------------------------------------
MAINTP="$STATE/maint.pid"; MAINTS="$STATE/maint.stat"; MAINTT="$STATE/maint.ts"

maint_running() { local pid; pid=$(cat "$MAINTP" 2>/dev/null); is_int "$pid" && kill -0 "$pid" 2>/dev/null; }
free_mb() { df -k /data 2>/dev/null | tail -n1 | awk '{ printf "%d", $(NF-2)/1024 }'; }
maint_stat() {   # state step started before after
  printf '%s|%s|%s|%s|%s|%s\n' "$1" "$2" "$3" "$4" "$5" "$(now)" > "$MAINTS"
}

maint_worker() {   # trim|dexopt|all  (jalan di latar belakang)
  local kind="$1" t0 b a
  echo $$ > "$MAINTP"
  trap 'rm -f "$MAINTP"; exit 0' TERM INT HUP
  t0=$(now); b=$(free_mb)
  log MAINT "mulai: $kind (ruang kosong ${b}MB)"
  case "$kind" in trim|all)
    maint_stat running cache "$t0" "$b" 0
    cmd package trim-caches 999G >/dev/null 2>&1
    maint_stat running trim "$t0" "$b" 0
    sm fstrim >/dev/null 2>&1 ;;
  esac
  case "$kind" in dexopt|all)
    maint_stat running dexopt "$t0" "$b" 0
    cmd package bg-dexopt-job >/dev/null 2>&1
    cmd package compile -m speed-profile -a >/dev/null 2>&1 ;;
  esac
  a=$(free_mb)
  maint_stat done - "$t0" "$b" "$a"
  now > "$MAINTT"
  log MAINT "selesai: $kind ($(( $(now) - t0 )) dtk, ruang kosong ${b}MB -> ${a}MB)"
  rm -f "$MAINTP"
}

c_maint() {   # trim|dexopt|all
  case "$1" in trim|dexopt|all) ;; *) echo "ERR pakai: maint trim|dexopt|all"; return 1 ;; esac
  maint_running && { echo "ERR perawatan masih berjalan"; return 1; }
  [ -f "$SESSION" ] && { echo "ERR tidak bisa dijalankan saat sesi game aktif"; return 1; }
  rm -f "$MAINTS"
  if command -v setsid >/dev/null 2>&1; then
    setsid sh "$SELF" maint-worker "$1" </dev/null >/dev/null 2>&1 &
  else
    nohup sh "$SELF" maint-worker "$1" </dev/null >/dev/null 2>&1 &
  fi
  local i=0
  while [ "$i" -lt 20 ]; do maint_running && break; sleep 0.1; i=$((i + 1)); done
  echo "OK perawatan '$1' berjalan di latar belakang"
}

c_maint_stop() {
  local pid; pid=$(cat "$MAINTP" 2>/dev/null)
  if is_int "$pid" && kill -0 "$pid" 2>/dev/null; then
    kill -TERM "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null
    cmd package cancel-bg-dexopt-job >/dev/null 2>&1
    rm -f "$MAINTP" "$MAINTS"
    log MAINT "dihentikan manual"
    echo "OK perawatan dihentikan"
  else
    rm -f "$MAINTP"; echo "OK tidak ada perawatan berjalan"
  fi
}

maint_tick() {   # dipanggil daemon saat idle & layar mati
  local last
  [ "$C_daily_maint" = 1 ] || return 0
  [ -f "$SESSION" ] && return 0
  maint_running && return 0
  last=$(cat "$MAINTT" 2>/dev/null); is_int "$last" || last=0
  [ $(( $(now) - last )) -ge 86400 ] || return 0
  screen_on && return 0
  batt_read
  [ "$B_plug" = 1 ] || return 0
  now > "$MAINTT"
  log MAINT "perawatan otomatis harian (layar mati & mengisi daya)"
  c_maint all >/dev/null
}

# ---------- 11b. Mode Halus Harian (permanen; nilai asli dicatat & bisa dikembalikan) ----
# Berbeda dari tweak sesi game: ini aktif terus untuk pemakaian sehari-hari
# (scroll, buka-tutup app, animasi). Semua nilai ASLI dicatat di daily.bak.
DAILYBAK="$STATE/daily.bak"

daily_set() {   # ns key value -> catat nilai asli sekali, lalu terapkan
  local prev; prev=$(sget "$1" "$2")
  [ "$prev" = "$3" ] && return 0
  grep -q "^set|$1|$2|" "$DAILYBAK" 2>/dev/null || printf 'set|%s|%s|%s\n' "$1" "$2" "$prev" >> "$DAILYBAK"
  settings put "$1" "$2" "$3" >/dev/null 2>&1
}
daily_restore_key() {   # ns key
  local l prev t="$DAILYBAK.tmp.$$"
  [ -s "$DAILYBAK" ] || return 0
  l=$(grep -m1 "^set|$1|$2|" "$DAILYBAK") || return 0
  prev="${l#set|$1|$2|}"
  if [ -z "$prev" ]; then settings delete "$1" "$2" >/dev/null 2>&1
  else settings put "$1" "$2" "$prev" >/dev/null 2>&1; fi
  grep -v "^set|$1|$2|" "$DAILYBAK" > "$t"; mv -f "$t" "$DAILYBAK"
  return 0
}
daily_dc_set() {   # ns key value (device_config, Android 12+)
  local prev; prev=$(device_config get "$1" "$2" 2>/dev/null | head -n1); [ "$prev" = null ] && prev=""
  [ "$prev" = "$3" ] && return 0
  grep -q "^dc|$1|$2|" "$DAILYBAK" 2>/dev/null || printf 'dc|%s|%s|%s\n' "$1" "$2" "$prev" >> "$DAILYBAK"
  device_config put "$1" "$2" "$3" >/dev/null 2>&1
}
daily_dc_restore() {   # ns key
  local l prev t="$DAILYBAK.tmp.$$"
  [ -s "$DAILYBAK" ] || return 0
  l=$(grep -m1 "^dc|$1|$2|" "$DAILYBAK") || return 0
  prev="${l#dc|$1|$2|}"
  if [ -z "$prev" ]; then device_config delete "$1" "$2" >/dev/null 2>&1
  else device_config put "$1" "$2" "$prev" >/dev/null 2>&1; fi
  grep -v "^dc|$1|$2|" "$DAILYBAK" > "$t"; mv -f "$t" "$DAILYBAK"
  return 0
}

daily_wanted() {   # ada setelan harian yang aktif / ada sisa backup?
  [ "$C_daily_refresh" != off ] || [ "$C_daily_anim" != default ] || [ "$C_daily_press" != default ] \
    || [ "$C_daily_phantom" = 1 ] || [ -s "$DAILYBAK" ]
}

apply_daily() {   # [force]
  local k max
  cfg_load
  daily_wanted || return 0
  if [ -f "$SESSION" ] && [ "$1" != force ]; then
    log DAILY "ditunda sampai sesi game selesai (nilai sesi sedang dipakai)"
    echo "NOTE Mode Halus Harian diterapkan setelah sesi game selesai."
    return 0
  fi
  [ -s "$CAPS" ] || caps_refresh
  max=$(device_max_fps)
  case "$C_daily_refresh" in
    max)      daily_set system peak_refresh_rate "$max"; daily_set system min_refresh_rate "$max" ;;
    adaptive) daily_restore_key system min_refresh_rate; daily_set system peak_refresh_rate "$max" ;;
    *)        daily_restore_key system peak_refresh_rate; daily_restore_key system min_refresh_rate ;;
  esac
  for k in window_animation_scale transition_animation_scale animator_duration_scale; do
    if [ "$C_daily_anim" = default ]; then daily_restore_key global "$k"; else daily_set global "$k" "$C_daily_anim"; fi
  done
  if [ "$C_daily_press" = default ]; then daily_restore_key secure long_press_timeout
  else daily_set secure long_press_timeout "$C_daily_press"; fi
  if [ "$SDK" -ge 31 ]; then
    if [ "$C_daily_phantom" = 1 ]; then
      daily_dc_set activity_manager max_phantom_processes 2147483647
      daily_set global settings_enable_monitor_phantom_procs false
    else
      daily_dc_restore activity_manager max_phantom_processes
      daily_restore_key global settings_enable_monitor_phantom_procs
    fi
  fi
  log DAILY "refresh=$C_daily_refresh($max) anim=$C_daily_anim sentuh=$C_daily_press phantom=$C_daily_phantom"
  return 0
}

daily_revert() {   # kembalikan SEMUA nilai asli (dipakai preset Bawaan & uninstall)
  local t l ns key
  [ -s "$DAILYBAK" ] || { rm -f "$DAILYBAK"; return 0; }
  cp -f "$DAILYBAK" "$DAILYBAK.rv" 2>/dev/null
  while IFS='|' read -r t ns key _ || [ -n "$t" ]; do
    case "$t" in set) daily_restore_key "$ns" "$key" ;; dc) daily_dc_restore "$ns" "$key" ;; esac
  done < "$DAILYBAK.rv"
  rm -f "$DAILYBAK.rv" "$DAILYBAK"
  log DAILY "semua nilai asli dikembalikan"
}

c_daily_preset() {
  local kv k v
  case "$1" in
    stock) set -- stock daily_refresh=off daily_anim=default daily_press=default daily_phantom=0 ;;
    halus) set -- halus daily_refresh=adaptive daily_anim=0.75 daily_press=default daily_phantom=1 ;;
    super) set -- super daily_refresh=max daily_anim=0.5 daily_press=300 daily_phantom=1 ;;
    *) echo "ERR preset tidak dikenal: $1 (stock|halus|super)"; return 1 ;;
  esac
  local name="$1"; shift
  for kv in "$@"; do
    k="${kv%%=*}"; v="${kv#*=}"
    cfg_valid "$k" "$v" && cfg_write "$k" "$v"
  done
  cfg_load
  if [ "$name" = stock ] && [ ! -f "$SESSION" ]; then daily_revert; rm -f "$STATE/daily_preset"
  else echo "$name" > "$STATE/daily_preset" 2>/dev/null; apply_daily; fi
  log CFG "preset harian=$name"
  echo "OK preset harian $name diterapkan"
}

full_factory_restore() {   # pemulihan menyeluruh ke kondisi awal pabrik (termasuk sisa versi lama)
  local p m x n=0
  # 1. Pulihkan layar, DPI & tata letak ikon launcher asli tanpa syarat
  reset_launcher_grid

  # 2. Pulihkan seluruh daftar beku yang tercatat di $FROZEN
  if [ -s "$FROZEN" ]; then
    while IFS='|' read -r p m x || [ -n "$p" ]; do
      is_proc "$p" || continue
      case "$m" in
        soft)    cmd appops set "${p%%:*}" RUN_ANY_IN_BACKGROUND "${x:-default}" >/dev/null 2>&1
                 cmd appops set "${p%%:*}" RUN_IN_BACKGROUND "${x:-default}" >/dev/null 2>&1
                 am set-inactive "${p%%:*}" false >/dev/null 2>&1 ;;
        freezer) am unfreeze "$p" >/dev/null 2>&1 ;;
        suspend) cmd package unsuspend --user 0 "$p" >/dev/null 2>&1 ;;
        disable) cmd package enable --user 0 "$p" >/dev/null 2>&1 ;;
      esac
      n=$((n + 1))
    done < "$FROZEN"
    rm -f "$FROZEN"
  fi

  # 3. Sapu bersih sisa efek di SEMUA aplikasi user (mengatasi sisa sesi/versi lama yang tidak tercatat)
  for p in $(cmd package list packages 2>/dev/null | sed 's/^package://' | tr -d '\r' | grep -E "$PKG_RE"); do
    # Pulihkan app yang tersuspensi
    cmd package unsuspend --user 0 "$p" >/dev/null 2>&1
    # Pulihkan app yang ter-disable oleh modul (kecuali memang disabled sejak awal)
    if ! grep -qxF "$p" "$STATE/sess.predisabled" 2>/dev/null; then
      case "$(cmd package list packages -3 -d 2>/dev/null)" in
        *"package:$p"*) cmd package enable --user 0 "$p" >/dev/null 2>&1 ;;
      esac
    fi
    # Kembalikan izin background AppOps & standby bucket jika tertahan di rare/restricted
    if cmd appops get "$p" RUN_ANY_IN_BACKGROUND 2>/dev/null | grep -q 'ignore'; then
      cmd appops set "$p" RUN_ANY_IN_BACKGROUND default >/dev/null 2>&1
      cmd appops set "$p" RUN_IN_BACKGROUND default >/dev/null 2>&1
      am set-inactive "$p" false >/dev/null 2>&1
      n=$((n + 1))
    fi
    case "$(am get-standby-bucket "$p" 2>/dev/null | tr -d ' \t\r\n')" in
      40|45|50) am set-standby-bucket "$p" working_set >/dev/null 2>&1 ;;
    esac
    # Bersihkan override Game Mode & Game Overlay per-game
    [ "$SDK" -ge 31 ] && device_config delete game_overlay "$p" >/dev/null 2>&1
    [ "$SDK" -ge 33 ] && cmd game reset "$p" >/dev/null 2>&1
  done

  # 4. Pulihkan tweak sistem, animasi, refresh rate, driver grafis & renderer
  ram_focus_restore
  tw_restore
  # Pastikan animasi sistem kembali ke 1.0 jika tertinggal di 0 atau 0.5 tanpa backup
  for x in window_animation_scale transition_animation_scale animator_duration_scale; do
    case "$(sget global "$x")" in
      0|0.0|0.25|0.5|0.75) settings put global "$x" 1.0 >/dev/null 2>&1 ;;
    esac
  done
  setprop debug.hwui.renderer "" >/dev/null 2>&1
  setprop debug.renderengine.backend "" >/dev/null 2>&1
  setprop debug.egl.force_msaa "" >/dev/null 2>&1
  settings delete global angle_gl_driver_selection_pkgs >/dev/null 2>&1
  settings delete global angle_gl_driver_selection_values >/dev/null 2>&1
  settings delete global "$K_PROD" >/dev/null 2>&1
  settings delete global "$K_PRE" >/dev/null 2>&1
  settings delete global "$K_OUT" >/dev/null 2>&1

  rm -f "$SESSION" "$STATE/sess.protected" "$STATE/sess.protected.pkgs" "$STATE/sess.targets" "$STATE/sess.user" "$STATE/sess.predisabled" "$STATE/wm.scaled" "$STATE/wm.orig"
  rm -f "$STATE/tguard" "$FPSL" "$FPSS" "$FPSLAYER"
  apply_daily
  log RESTORE "pemulihan menyeluruh selesai ($n entri aplikasi & layar dipulihkan ke awal)"
  echo "$n"
}

# ---------- 12. Sesi game -----------------------------------------------------
session_get() { grep -m1 "^$1=" "$SESSION" 2>/dev/null | cut -d= -f2-; }

notify() {
  [ "$C_notify" = 1 ] && [ "$SDK" -ge 29 ] || return 0
  cmd notification post -S bigtext -t "$1" grimrf "$2" >/dev/null 2>&1
}

_session_restore() {   # -> jumlah app dipulihkan
  local n g
  g=$(session_get game)
  n=$(unfreeze_all)
  ram_focus_restore
  restore_legacy_render "$g"
  tw_restore
  rm -f "$SESSION" "$STATE/sess.protected" "$STATE/sess.protected.pkgs" "$STATE/sess.targets" "$STATE/sess.user" "$STATE/sess.predisabled" "$STATE/tguard" "$FPSL"
  apply_daily >/dev/null     # nilai Halus Harian kembali setelah tweak sesi dilepas
  echo "$n"
}

session_begin() {   # pkg source
  local p="$1" src="${2:-manual}" mode cur n line
  is_pkg "$p" || { echo "ERR paket tidak valid"; return 1; }
  lock || { echo "ERR sibuk"; return 1; }
  if [ -f "$SESSION" ]; then
    cur=$(session_get game)
    if [ "$cur" = "$p" ]; then unlock; echo "OK sesi sudah aktif"; return 0; fi
    log SESSION "ganti game $cur -> $p"
    _session_restore >/dev/null
  fi
  cfg_load
  [ -f "$CAPS" ] || caps_refresh
  mode="$C_freeze_mode"
  [ "$mode" = freezer ] && [ "$(cap freezer)" != 1 ] && { log WARN "freezer tidak didukung -> soft"; mode=soft; }
  [ "$mode" = suspend ] && [ "$SDK" -lt 28 ] && mode=soft
  rm -f "$SNOOZE" "$FPSL" "$FPSS" "$FPSLAYER" "$STATE/tguard"
  printf 'game=%s\nsource=%s\nmode=%s\nstarted=%s\n' "$p" "$src" "$mode" "$(now)" > "$SESSION"
  log SESSION "MULAI $p (sumber=$src, freeze=$([ "$C_freeze_enabled" = 1 ] && echo "$mode" || echo off))"
  G_fps=off; G_down=off; G_gmode=default
  line=$(game_line "$p") && {
    game_parse "$line"
    G_down=off; rm -f "$STATE/has_down.$p"
    # Jika user mengatur batas FPS tapi lupa mengubah gmode dari default, otomatis pakai performance
    if [ "$G_gmode" = default ] && [ "$G_fps" != off ]; then
      G_gmode=performance
    fi
    if [ "$G_gmode" != default ]; then
      if [ "$(fg_pkg)" = "$p" ]; then
        FORCE_APPLY_NOW=1 apply_gamemode "$p" "$G_gmode" "$G_down" "$G_fps" >/dev/null
      else
        apply_gamemode "$p" "$G_gmode" "$G_down" "$G_fps" >/dev/null
        restore_legacy_render
      fi
    fi
    if [ "${G_hwui:-global}" != global ]; then
      local _hv="$G_hwui"
      [ "$_hv" = default ] && _hv=""
      tw_prop debug.hwui.renderer "$_hv"
    fi
  }
  session_tweaks
  n=0
  if [ "$C_freeze_enabled" = 1 ]; then
    build_protected "$p" "$STATE/sess"
    build_targets "$mode" "$STATE/sess"
    n=$(freeze_phase fast)
  fi
  ram_focus_apply "$p"
  unlock
  notify "Game Mode aktif" "$p - $n aplikasi dibekukan (mode $mode)"
  echo "OK sesi dimulai, $n app dibekukan"
}

session_deep() {
  local n
  [ -f "$SESSION" ] || return 0
  lock || return 1
  n=$(freeze_phase deep)
  unlock
  [ "${n:-0}" -gt 0 ] && echo "OK +$n app dibekukan (deep)"
  return 0
}

session_end() {   # reason
  local g st n dur
  [ -f "$SESSION" ] || { echo "OK tidak ada sesi"; return 0; }
  lock || { echo "ERR sibuk"; return 1; }
  g=$(session_get game); st=$(session_get started)
  local fs fa=0 fl=0 fm=0 fj=0 fn=0
  fs=$(fps_summary)
  [ -n "$fs" ] && IFS='|' read -r fa fl fm fj fn <<EOF4
$fs
EOF4
  n=$(_session_restore)
  dur=$(( $(now) - ${st:-0} ))
  log SESSION "SELESAI $g (${1:-manual}) durasi=$((dur / 60))m$((dur % 60))s, $n app dipulihkan$([ -n "$fs" ] && echo ", FPS rata-rata $fa (1% low $fl, jank ${fj}%)")"
  printf '%s|%s|%s|%s|%s|%s|%s\n' "$g" "$dur" "${n:-0}" "$(now)" "$fa" "$fl" "$fj" > "$STATE/last_session" 2>/dev/null
  printf '%s|%s|%s|%s|%s|%s|%s\n' "$g" "$dur" "${n:-0}" "$(now)" "$fa" "$fl" "$fj" >> "$STATE/history" 2>/dev/null
  [ "$(wc -l < "$STATE/history" 2>/dev/null || echo 0)" -gt 60 ] && { tail -n 40 "$STATE/history" > "$STATE/history.t" && mv -f "$STATE/history.t" "$STATE/history"; }
  unlock
  cfg_load
  notify "Game Mode selesai" "$g - $n aplikasi dipulihkan"
  echo "OK sesi selesai, $n app dipulihkan"
}

restore_all() {   # pemulihan menyeluruh ke kondisi awal - selalu aman dipanggil
  local n
  lock || true
  n=$(full_factory_restore)
  unlock
  echo "OK $n app dipulihkan, ukuran ikon, layar & semua setelan dikembalikan ke awal"
}

pkg_installed() { [ -n "$(cmd package path "$1" 2>/dev/null)" ]; }

start_app() {
  local comp out
  comp=$(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER "$1" 2>/dev/null | tail -n1 | tr -d '\r')
  case "$comp" in
    */*) out=$(am start -n "$comp" -a android.intent.action.MAIN -c android.intent.category.LAUNCHER 2>&1)
         case "$out" in *rror*|*xception*|*"not started"*) log WARN "am start $comp: $(printf '%s' "$out" | tail -n1)" ;; *) return 0 ;; esac ;;
  esac
  out=$(monkey -p "$1" -c android.intent.category.LAUNCHER 1 2>&1)
  case "$out" in *"No activities"*|*aborted*|*rror*) log WARN "monkey $1: $(printf '%s' "$out" | tail -n1)"; return 1 ;; esac
  return 0
}

c_launch() {
  local p="$1" line was=0 v r
  is_pkg "$p" || { echo "ERR paket tidak valid"; return 1; }
  pkg_installed "$p" || { echo "ERR $p tidak terpasang di perangkat"; return 1; }
  line=$(game_line "$p") || { c_game_add "$p" >/dev/null; line=$(game_line "$p"); }
  game_parse "$line"
  pkg_running "$p" && was=1
  r=$(session_begin "$p" launch | tail -n1)
  case "$r" in ERR*) echo "$r"; return 1 ;; esac
  if [ "$G_hwui" != global ]; then
    v="$G_hwui"; [ "$v" = default ] && v=""
    lock && { tw_prop debug.hwui.renderer "$v"; unlock; }
    [ "$was" = 1 ] && echo "NOTE Game sudah berjalan: renderer per game aktif setelah game di-restart."
  fi
  if ! start_app "$p"; then
    session_end "gagal membuka game" >/dev/null
    echo "ERR gagal membuka $p - sesi dibatalkan & app dipulihkan"
    return 1
  fi
  daemon_start >/dev/null
  session_deep >/dev/null
  # Tunggu jendela game masuk ke layar penuh (in-game) lalu aktifkan downscale khusus game
  if [ "$G_down" != off ] && [ -n "$G_down" ]; then
    local _wi=0
    while [ "$_wi" -lt 20 ]; do
      if [ "$(fg_pkg)" = "$p" ]; then
        sync_game_resolution "$p"
        break
      fi
      sleep 0.3
      _wi=$((_wi + 1))
    done
  fi
  echo "OK $p diluncurkan - $(frozen_count) app dibekukan"
}
frozen_count() { [ -s "$FROZEN" ] && cut -d'|' -f1 "$FROZEN" | sed 's/:.*//' | sort -u | wc -l | tr -d ' ' || echo 0; }

# ---------- 13. Daemon --------------------------------------------------------
daemon_running() {
  local pid
  [ -f "$PIDF" ] || return 1
  pid=$(cat "$PIDF" 2>/dev/null); is_int "$pid" || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  grep -q grimrf "/proc/$pid/cmdline" 2>/dev/null
}

daemon_start() {
  daemon_running && { echo "OK daemon sudah berjalan"; return 0; }
  rm -f "$STOPREQ"
  if command -v setsid >/dev/null 2>&1; then
    setsid sh "$SELF" daemon </dev/null >/dev/null 2>&1 &
  else
    nohup sh "$SELF" daemon </dev/null >/dev/null 2>&1 &
  fi
  # tunggu sampai daemon benar-benar tercatat -> status yang dibaca UI langsung akurat
  local i=0
  while [ "$i" -lt 25 ]; do daemon_running && break; sleep 0.1; i=$((i + 1)); done
  if daemon_running; then echo "OK daemon berjalan"; else echo "OK daemon dijadwalkan"; fi
}

daemon_stop() {
  local pid i=0
  daemon_running || { rm -f "$PIDF"; echo "OK daemon tidak berjalan"; return 0; }
  pid=$(cat "$PIDF")
  touch "$STOPREQ"
  kill -TERM "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
  kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null
  rm -f "$PIDF" "$STOPREQ"
  log DAEMON "dihentikan"
  echo "OK daemon dihentikan"
}

daemon_on_term() {
  rm -f "$PIDF"
  wm size reset >/dev/null 2>&1
  wm density reset >/dev/null 2>&1
  rm -f "$STATE/wm.scaled"
  if [ ! -f "$STOPREQ" ] && [ -f "$SESSION" -o -s "$FROZEN" -o -f "$STATE/wm.scaled" ]; then
    log DAEMON "dihentikan dari luar (plugin dimatikan/diupdate) -> restore terlepas"
    # Worker satu-kali & berumur pendek: sengaja dilepas dari penanda plugin agar
    # app yang dibekukan tetap dipulihkan walau GrimFox mematikan proses plugin.
    if command -v setsid >/dev/null 2>&1; then
      setsid env -u GRIMFOX_PLUGIN -u AXERON_PLUGIN sh "$SELF" restore </dev/null >/dev/null 2>&1 &
    else
      env -u GRIMFOX_PLUGIN -u AXERON_PLUGIN nohup sh "$SELF" restore </dev/null >/dev/null 2>&1 &
    fi
  fi
  rm -f "$STOPREQ"
  exit 0
}

watchdog_pass() {
  local n
  lock || return 0
  n=$(freeze_phase watch)
  unlock
  return 0
}

daemon_loop() {
  local tick=0 t g st fg last_seen=0 sess_game="" scr=1 sz
  if daemon_running; then exit 0; fi      # cegah 2 daemon
  echo $$ > "$PIDF"
  rm -f "$STOPREQ"
  trap daemon_on_term TERM INT HUP
  log DAEMON "aktif (pid $$, sdk $SDK)"
  while :; do
    # hanya satu daemon: jika pid file bukan milik kita (daemon lain menang), keluar
    [ "$(cat "$PIDF" 2>/dev/null)" = "$$" ] || { log DAEMON "instance ganda/pid hilang -> keluar (pid $$)"; exit 0; }
    cfg_load
    tick=$((tick + 1)); t=$(now)
    if [ "$scr" = 0 ] || [ $((tick % 4)) -eq 1 ]; then screen_on && scr=1 || scr=0; fi
    if [ -f "$SESSION" ]; then
      g=$(session_get game); st=$(session_get started); is_int "$st" || st=$t
      [ "$g" != "$sess_game" ] && { sess_game="$g"; last_seen=$t; }
      if [ "$scr" = 0 ]; then
        last_seen=$t                                   # layar mati: jeda hitung mundur & pulihkan render game
        restore_legacy_render "$g"
        pkg_running "$g" || { [ $((t - st)) -ge 3 ] && session_end "game ditutup" >/dev/null; }
        sleep 6; continue
      fi
      fg=$(fg_pkg)
      if [ $((t - st)) -ge 3 ] && ! pkg_running "$g"; then
        session_end "game ditutup" >/dev/null; sess_game=""
      elif [ "$fg" = "$g" ]; then
        last_seen=$t
        [ "$C_fps_monitor" = 1 ] && [ $((tick % 2)) -eq 0 ] && fps_session_sample "$g"
        { [ "$C_thermal_guard" = 1 ] || [ -f "$STATE/tguard" ]; } && [ $((tick % 5)) -eq 0 ] && thermal_guard_tick "$g"
      else
        if [ $((t - last_seen)) -ge "$C_grace_sec" ]; then
          session_end "game di background ${C_grace_sec}s" >/dev/null; sess_game=""
        fi
      fi
      [ -f "$SESSION" ] && [ "$C_watchdog" = 1 ] && [ $((tick % 10)) -eq 0 ] && watchdog_pass
    else
      sess_game=""
      if [ "$C_auto_mode" != 1 ] && [ "$C_daily_maint" != 1 ]; then log DAEMON "idle & deteksi otomatis mati -> keluar"; break; fi
      if [ "$scr" = 0 ]; then [ $((tick % 6)) -eq 0 ] && maint_tick; sleep 10; continue; fi
      if [ "$C_auto_mode" != 1 ]; then sleep 30; continue; fi
      fg=$(fg_pkg)
      if [ -n "$fg" ]; then
        sz=$(cat "$SNOOZE" 2>/dev/null)
        if [ -n "$sz" ] && [ "$fg" != "$sz" ]; then rm -f "$SNOOZE"; sz=""; fi
        if [ "$fg" != "$sz" ] && is_game "$fg" && pkg_running "$fg"; then
          session_begin "$fg" auto >/dev/null
          session_deep >/dev/null
          sess_game="$fg"; last_seen=$(now)
        fi
      fi
    fi
    [ $((tick % 200)) -eq 0 ] && log_rotate
    sleep "$C_poll_sec"
  done
  rm -f "$PIDF"
}

# ---------- 14. Output JSON ---------------------------------------------------
# Semua *_obj mencetak JSON TANPA newline (dipakai ulang oleh "state").
numor0() { is_int "$1" && printf '%s' "$1" || printf 0; }
numf()   { case "$1" in ''|*[!0-9.]*|*.*.*) printf 0 ;; *) printf '%s' "$1" ;; esac; }
word()   { case "$1" in *[!A-Za-z0-9_.-]*) printf '' ;; *) printf '%s' "$1" ;; esac; }

out_status_obj() {
  local d=false s=false g="" src="" mode="" st=0 fz=0 dpid=0
  if daemon_running; then d=true; dpid=$(cat "$PIDF" 2>/dev/null); fi
  if [ -f "$SESSION" ]; then
    s=true; g=$(session_get game); src=$(session_get source); mode=$(session_get mode); st=$(session_get started)
    is_pkg "$g" || g=""
  fi
  fz=$(frozen_count)
  local rtot ravail rfreed=0 rst
  rtot=$(ram_total_mb); ravail=$(ram_avail_mb)
  if [ -s "$STATE/ram.stat" ]; then
    rst=$(cat "$STATE/ram.stat" 2>/dev/null)
    rfreed=${rst##*|}
  fi
  printf '{"version":"%s","sdk":%s,"bb":%s,"daemon":%s,"dpid":%s,"ram_total":%s,"ram_avail":%s,"ram_freed":%s,"session":{"active":%s,"game":"%s","source":"%s","mode":"%s","started":%s,"frozen":%s},"leftover":%s,"hwui_prop":"%s","msaa_prop":"%s","now":%s}' \
    "$VERSION" "$(numor0 "$SDK")" "$(numor0 "$GRF_BB")" "$d" "$(numor0 "$dpid")" "$(numor0 "$rtot")" "$(numor0 "$ravail")" "$(numor0 "$rfreed")" "$s" "$g" "$(word "$src")" "$(word "$mode")" \
    "$(numor0 "$st")" "$(numor0 "$fz")" "$([ "$s" = false ] && [ -s "$FROZEN" ] && echo true || echo false)" \
    "$(jesc "$(getprop debug.hwui.renderer)")" "$(jesc "$(getprop debug.egl.force_msaa)")" "$(now)"
}
out_status() { printf '{"ok":true,'; out_status_obj | sed 's/^{//'; echo; }

capn() { numor0 "$(cap "$1")"; }
out_info_obj() {
  local rates; rates=$(cap rates); case "$rates" in *[!0-9,]*) rates="" ;; esac
  printf '{"sdk":%s,"release":"%s","model":"%s","soc":"%s","gpu":"%s","vulkan":%s,"angle":%s,"game_driver":%s,"prerelease_driver":%s,"cmd_game":%s,"game_set":%s,"freezer":%s,"fixed_perf":%s,"suspend":%s,"rates":[%s],"uid":"%s","version":"%s","moddir":"%s","data":"%s"}' \
    "$(capn sdk)" "$(jesc "$(cap release)")" "$(jesc "$(cap model)")" "$(jesc "$(cap soc)")" "$(jesc "$(cap gpu)")" \
    "$(capn vulkan)" "$(capn angle)" "$(capn game_driver)" "$(capn prerelease_driver)" "$(capn cmd_game)" "$(capn game_set)" \
    "$(capn freezer)" "$(capn fixed_perf)" "$(capn suspend)" "$rates" "$(word "$(cap uid)")" "$VERSION" "$(jesc "$MODDIR")" "$(jesc "$DATA")"
}
out_info() { out_info_obj; echo; }

out_config_obj() {
  local k v first=1
  cfg_load
  printf '{'
  for k in $CFG_KEYS; do
    eval "v=\$C_$k"
    [ $first = 1 ] && first=0 || printf ','
    printf '"%s":"%s"' "$k" "$v"
  done
  printf '}'
}
out_config() { out_config_obj; echo; }

# cache daftar paket terpasang (30 dtk) -> flag "installed" murah untuk polling UI
pkgs_cache() {
  local age=999 m
  if [ -s "$PKGCACHE" ]; then
    m=$(stat -c %Y "$PKGCACHE" 2>/dev/null); is_int "$m" && age=$(( $(now) - m ))
  fi
  [ "$age" -lt 30 ] && [ "$age" -ge 0 ] && return 0
  cmd package list packages 2>/dev/null | sed 's/^package://' | tr -d '\r' > "$PKGCACHE.$$"
  if [ -s "$PKGCACHE.$$" ]; then mv -f "$PKGCACHE.$$" "$PKGCACHE"; else rm -f "$PKGCACHE.$$"; fi
}

out_games_obj() {
  local l first=1 inst
  [ "$1" = inst ] && pkgs_cache
  printf '['
  if [ -f "$GAMES" ]; then
    while IFS= read -r l || [ -n "$l" ]; do
      [ -z "$l" ] && continue
      game_parse "$l"; is_pkg "$G_pkg" || continue
      game_field_valid driver "$G_driver" || G_driver=default
      game_field_valid gmode "$G_gmode" || G_gmode=default
      G_down=off
      game_field_valid fps "$G_fps" || G_fps=off
      game_field_valid hwui "$G_hwui" || G_hwui=global
      inst=true
      [ "$1" = inst ] && [ -s "$PKGCACHE" ] && ! grep -qxF "$G_pkg" "$PKGCACHE" && inst=false
      [ $first = 1 ] && first=0 || printf ','
      printf '{"pkg":"%s","driver":"%s","gmode":"%s","downscale":"%s","fps":"%s","hwui":"%s","installed":%s}' \
        "$G_pkg" "$G_driver" "$G_gmode" "$G_down" "$G_fps" "$G_hwui" "$inst"
    done < "$GAMES"
  fi
  printf ']'
}
out_games() { out_games_obj inst; echo; }

pkg_array() {   # file -> ["a","b"]
  local l first=1
  printf '['
  if [ -f "$1" ]; then
    while IFS= read -r l || [ -n "$l" ]; do
      is_pkg "$l" || continue
      [ $first = 1 ] && first=0 || printf ','
      printf '"%s"' "$l"
    done < "$1"
  fi
  printf ']'
}

# Satu snapshot lengkap & konsisten -> sumber kebenaran tunggal untuk WebUI

# ---------- Profil performa, suhu & ringkasan sesi ----------------------------
c_profile() {
  local p="$1" kv k v
  case "$p" in
    hemat)    set -- freeze_enabled=1 freeze_mode=soft freeze_scope=running kill_bg=0 anim_scale=default fixed_perf=0 poll_sec=6 no_headsup=0 wifi_lowlat=0 thermal_guard=0 fps_monitor=0 ;;
    seimbang) set -- freeze_enabled=1 freeze_mode=soft freeze_scope=all kill_bg=1 anim_scale=0.5 fixed_perf=0 poll_sec=3 no_headsup=1 thermal_guard=0 fps_monitor=1 ;;
    maksimal) set -- freeze_enabled=1 freeze_mode=freezer freeze_scope=all kill_bg=1 anim_scale=0.25 fixed_perf=1 poll_sec=2 no_headsup=1 wifi_lowlat=1 thermal_guard=1 fps_monitor=1 ;;
    *) echo "ERR profil tidak dikenal: $p (hemat|seimbang|maksimal)"; return 1 ;;
  esac
  for kv in "$@"; do
    k="${kv%%=*}"; v="${kv#*=}"
    cfg_valid "$k" "$v" && cfg_write "$k" "$v"
  done
  echo "$p" > "$STATE/profile" 2>/dev/null
  log CFG "profil=$p"
  cfg_load
  echo "OK profil $p diterapkan"
}

out_extra() {
  local prof dprof g dur n at fa fl fj hist="" sep="" hg hd hn ha hfa hfl hfj
  local fcur=0 favg=0 fp99=0 fjank=0 ffr=0 fts=0 mst mstep mt0 mb ma mend mlast
  prof=$(cat "$STATE/profile" 2>/dev/null); case "$prof" in hemat|seimbang|maksimal) ;; *) prof="" ;; esac
  dprof=$(cat "$STATE/daily_preset" 2>/dev/null); case "$dprof" in stock|halus|super) ;; *) dprof="" ;; esac
  cfg_load
  batt_read
  g=""; dur=0; n=0; at=0; fa=0; fl=0; fj=0
  [ -s "$STATE/last_session" ] && IFS='|' read -r g dur n at fa fl fj < "$STATE/last_session"
  case "$g" in *[!A-Za-z0-9_.]*) g="" ;; esac
  is_int "$dur" || dur=0; is_int "$n" || n=0; is_int "$at" || at=0
  fa=$(numf "$fa"); fl=$(numf "$fl"); fj=$(numf "$fj")
  if [ -s "$STATE/history" ]; then
    while IFS='|' read -r hg hd hn ha hfa hfl hfj; do
      case "$hg" in ""|*[!A-Za-z0-9_.]*) continue ;; esac
      is_int "$hd" && is_int "$hn" && is_int "$ha" || continue
      hist="$hist$sep{\"game\":\"$hg\",\"dur\":$hd,\"n\":$hn,\"at\":$ha,\"fps\":$(numf "$hfa"),\"low\":$(numf "$hfl"),\"jank\":$(numf "$hfj")}"; sep=","
    done <<EOFH
$(tail -n 20 "$STATE/history")
EOFH
  fi
  # FPS live (hanya valid bila sesi aktif & sampel masih baru)
  if [ -f "$SESSION" ] && [ -s "$FPSL" ]; then
    IFS='|' read -r fcur favg fp99 fjank ffr fts < "$FPSL"
    is_int "$fts" || fts=0
    [ $(( $(now) - fts )) -le 20 ] || { fcur=0; favg=0; fp99=0; fjank=0; ffr=0; }
    fcur=$(numf "$fcur"); favg=$(numf "$favg"); fp99=$(numf "$fp99"); fjank=$(numf "$fjank")
  fi
  # perawatan
  mst=idle; mstep=""; mt0=0; mb=0; ma=0; mend=0
  if [ -s "$MAINTS" ]; then IFS='|' read -r mst mstep mt0 mb ma mend < "$MAINTS"; fi
  case "$mst" in running|done) ;; *) mst=idle ;; esac
  [ "$mst" = running ] && ! maint_running && mst=stopped
  case "$mstep" in cache|trim|dexopt|-) ;; *) mstep="" ;; esac
  is_int "$mb" || mb=0; is_int "$ma" || ma=0; is_int "$mend" || mend=0
  mlast=$(cat "$MAINTT" 2>/dev/null); is_int "$mlast" || mlast=0
  printf '{"profile":"%s","dpreset":"%s","bat":{"level":%s,"temp":%s,"charging":%s,"plugged":%s},"last":{"game":"%s","dur":%s,"n":%s,"at":%s,"fps":%s,"low":%s,"jank":%s},"hist":[%s],' \
    "$prof" "$dprof" "$B_lvl" "$B_tmp" "$B_chg" "$B_plug" "$g" "$dur" "$n" "$at" "$fa" "$fl" "$fj" "$hist"
  printf '"fps":{"on":%s,"cur":%s,"avg":%s,"p99":%s,"jank":%s,"frames":%s,"guard":%s},' \
    "$C_fps_monitor" "$fcur" "$favg" "$fp99" "$fjank" "$(numor0 "$ffr")" "$([ -f "$STATE/tguard" ] && echo true || echo false)"
  printf '"maint":{"state":"%s","step":"%s","started":%s,"before":%s,"after":%s,"ended":%s,"last":%s},' \
    "$mst" "$mstep" "$(numor0 "$mt0")" "$mb" "$ma" "$mend" "$mlast"
  printf '"daily":{"refresh":"%s","anim":"%s","press":"%s","phantom":%s,"hz":"%s","animnow":"%s","pressnow":"%s"}}\n' \
    "$C_daily_refresh" "$C_daily_anim" "$C_daily_press" "$C_daily_phantom" \
    "$(jesc "$(sget system peak_refresh_rate)/$(sget system min_refresh_rate)")" "$(jesc "$(sget global window_animation_scale)")" "$(jesc "$(sget secure long_press_timeout)")"
}


# ---------- Cadangan & impor pengaturan --------------------------------------
BK_DIR="$DATA/backup"
c_backup() {
  local f="$BK_DIR/zperfomance-backup.conf" ext=/sdcard/ZPERFOMANCE
  mkdir -p "$BK_DIR" 2>/dev/null
  { echo "#ZPERFOMANCE-BACKUP 1"; echo "[cfg]"; cat "$CFG" 2>/dev/null
    echo "[games]"; cat "$GAMES" 2>/dev/null; echo "[wl]"; cat "$WL" 2>/dev/null; } > "$f" 2>/dev/null || { echo "ERR gagal menulis cadangan"; return 1; }
  if mkdir -p "$ext" 2>/dev/null && cp -f "$f" "$ext/zperfomance-backup.conf" 2>/dev/null; then
    log BACKUP "cadangan dibuat ($ext)"; echo "OK cadangan tersimpan: $ext/zperfomance-backup.conf"
  else
    log BACKUP "cadangan dibuat ($f)"; echo "OK cadangan tersimpan: $f"
  fi
}
c_backup_restore() {
  local f="$BK_DIR/zperfomance-backup.conf" ext=/sdcard/ZPERFOMANCE/zperfomance-backup.conf sec="" l k v nc=0 ng=0 nw=0
  [ -s "$ext" ] && f="$ext"
  [ -s "$f" ] || { echo "ERR tidak ada file cadangan"; return 1; }
  head -n1 "$f" | grep -q '^#ZPERFOMANCE-BACKUP' || { echo "ERR format cadangan tidak dikenal"; return 1; }
  : > "$GAMES.new"; : > "$WL.new"
  while IFS= read -r l || [ -n "$l" ]; do
    case "$l" in "#"*|"") continue ;; "[cfg]") sec=cfg; continue ;; "[games]") sec=games; continue ;; "[wl]") sec=wl; continue ;; esac
    case "$sec" in
      cfg) k="${l%%=*}"; v="${l#*=}"
           case " $CFG_KEYS " in *" $k "*) cfg_valid "$k" "$v" && { cfg_write "$k" "$v"; nc=$((nc+1)); } ;; esac ;;
      games) case "$l" in *[!A-Za-z0-9_.\|:-]*) ;; *.*"|"*) echo "$l" >> "$GAMES.new"; ng=$((ng+1)) ;; esac ;;
      wl) case "$l" in *[!A-Za-z0-9_.]*) ;; *.*) echo "$l" >> "$WL.new"; nw=$((nw+1)) ;; esac ;;
    esac
  done < "$f"
  mv -f "$GAMES.new" "$GAMES"; mv -f "$WL.new" "$WL"
  cfg_load
  log BACKUP "dipulihkan: cfg=$nc game=$ng wl=$nw"
  echo "OK dipulihkan: $nc pengaturan, $ng game, $nw whitelist"
}

out_state() {
  local last
  cfg_load
  [ -s "$CAPS" ] || caps_refresh
  # self-heal: deteksi otomatis ON tapi daemon mati (mis. server GrimFox restart)
  if { [ "$C_auto_mode" = 1 ] || [ "$C_daily_maint" = 1 ]; } && ! daemon_running; then
    last=$(cat "$STATE/heal.ts" 2>/dev/null); is_int "$last" || last=0
    if [ $(( $(now) - last )) -ge 20 ]; then
      now > "$STATE/heal.ts"; log DAEMON "self-heal: daemon tidak berjalan -> dijalankan ulang"
      daemon_start >/dev/null
    fi
  fi
  printf '{"ok":true,"api":2,"status":'; out_status_obj
  printf ',"cfg":'; out_config_obj
  printf ',"games":'; out_games_obj inst
  printf ',"wl":'; pkg_array "$WL"
  printf ',"caps":'; out_info_obj
  printf '}\n'
}

# ---------- 14b. Diagnostik --------------------------------------------------
# dk id level(1=ok 0=gagal 2=info) label detail
dk() {
  if [ "$DK_TEXT" = 1 ]; then
    case "$2" in 1) printf '  [OK]   ' ;; 0) printf '  [GAGAL]' ;; *) printf '  [INFO] ' ;; esac
    printf ' %s: %s\n' "$3" "$4"; return 0
  fi
  [ "$DK_FIRST" = 1 ] && DK_FIRST=0 || printf ','
  printf '{"id":"%s","lvl":%s,"label":"%s","detail":"%s"}' "$1" "$2" "$(jesc "$3")" "$(jesc "$4")"
}
c_doctor() {
  local v n t fg ctx lp
  DK_FIRST=1; [ "$1" = text ] && DK_TEXT=1 || DK_TEXT=0
  cfg_load
  [ -s "$CAPS" ] || caps_refresh
  [ "$DK_TEXT" = 1 ] && echo "Diagnostik ZPERFOMANCE v$VERSION" || printf '{"version":"%s","checks":[' "$VERSION"
  if [ "$GRIMFOX" = true ] || [ "$AXERON" = true ]; then v=1; else v=2; fi
  dk env "$v" "Lingkungan GrimFox/AxManager" "GRIMFOX=${GRIMFOX:-?} AXERON=${AXERON:-?} ver=${GRIMFOXVER:-${AXERONVER:-?}} plugin=${GRIMFOX_PLUGIN:-${AXERON_PLUGIN:-?}}"
  ctx=$(tr -d '\0' < /proc/self/attr/current 2>/dev/null)
  dk uid 1 "Identitas proses" "uid=$(id -u 2>/dev/null) ${ctx:-}"
  if [ "$GRF_BB" = 1 ]; then dk bb 1 "BusyBox GrimFox" "aktif (standalone)"; else dk bb 2 "BusyBox GrimFox" "tidak ditemukan - pakai toolbox sistem"; fi
  if [ -f "$MODDIR/module.prop" ]; then dk moddir 1 "Folder plugin" "$MODDIR"; else dk moddir 0 "Folder plugin" "$MODDIR (module.prop tidak ada)"; fi
  t="$STATE/.wtest.$$"
  if echo ok > "$t" 2>/dev/null && [ "$(cat "$t" 2>/dev/null)" = ok ]; then rm -f "$t"; dk data 1 "Folder data (baca/tulis)" "$DATA"
  else dk data 0 "Folder data (baca/tulis)" "$DATA tidak bisa ditulis"; fi
  if [ "$SDK" -ge 26 ]; then dk sdk 1 "Android" "$(getprop ro.build.version.release) (SDK $SDK)"; else dk sdk 0 "Android" "SDK $SDK - butuh 26+"; fi
  n=$(cmd package list packages -3 2>/dev/null | grep -c '^package:')
  if [ "${n:-0}" -gt 0 ]; then dk pm 1 "Daftar aplikasi (cmd package)" "$n app user"; else dk pm 0 "Daftar aplikasi (cmd package)" "kosong / ditolak"; fi
  v=$(settings get global zen_mode 2>&1 | head -n1)
  case "$v" in *xception*|*rror*|*enied*|"") dk settings 0 "Akses settings" "${v:-tidak ada output}" ;; *) dk settings 1 "Akses settings" "zen_mode=$v" ;; esac
  setprop debug.grimrf.probe 1 2>/dev/null; v=$(getprop debug.grimrf.probe); setprop debug.grimrf.probe "" 2>/dev/null
  if [ "$v" = 1 ]; then dk setprop 1 "setprop debug.* (renderer)" "diizinkan"; else dk setprop 2 "setprop debug.* (renderer)" "dibatasi ROM (pakai Driver ANGLE per-game)"; fi
  v=$(cmd appops get com.android.shell RUN_ANY_IN_BACKGROUND 2>&1 | head -n1)
  case "$v" in *xception*|*rror*|*enied*) dk appops 0 "AppOps (Soft Freeze)" "$v" ;; *) dk appops 1 "AppOps (Soft Freeze)" "${v:-OK}" ;; esac
  fg=$(fg_pkg)
  if [ -n "$fg" ]; then dk fg 1 "Deteksi aplikasi di layar" "$fg"; else dk fg 0 "Deteksi aplikasi di layar" "gagal membaca dumpsys activity/window"; fi
  n=$(running_procs | wc -l | tr -d ' ')
  if [ "${n:-0}" -gt 0 ]; then dk ps 1 "Daftar proses (ps)" "$n proses app terlihat"; else dk ps 0 "Daftar proses (ps)" "tidak ada proses app terlihat (izin baca /proc?)"; fi
  if [ -x "$PIDOF_BIN" ]; then dk pidof 1 "pidof" "$PIDOF_BIN"; else dk pidof 2 "pidof" "tidak ada - fallback ps"; fi
  if [ "$(cap cmd_game)" = 1 ]; then dk game 1 "Game Mode (cmd game)" "tersedia"; else dk game 2 "Game Mode (cmd game)" "tidak tersedia di device ini"; fi
  if [ "$(cap freezer)" = 1 ]; then dk freezer 1 "Cgroup freezer (am freeze)" "tersedia"; else dk freezer 2 "Cgroup freezer (am freeze)" "tidak tersedia - mode Freezer jatuh ke Soft"; fi
  v=$(dumpsys SurfaceFlinger --list 2>/dev/null | head -n1)
  if [ -n "$v" ]; then dk sflist 1 "Monitor FPS (SurfaceFlinger --list)" "layer terbaca"; else dk sflist 2 "Monitor FPS (SurfaceFlinger --list)" "tidak terbaca - FPS live tidak tersedia di ROM ini"; fi
  if [ "$SDK" -ge 31 ]; then
    v=$(device_config get activity_manager max_phantom_processes 2>&1 | head -n1)
    case "$v" in *xception*|*rror*|*enied*) dk phantom 2 "device_config (perbaikan proses latar)" "ditolak: $v" ;; *) dk phantom 1 "device_config (perbaikan proses latar)" "dapat dibaca (nilai: ${v:-?})" ;; esac
  fi
  if daemon_running; then dk daemon 1 "Daemon" "berjalan (pid $(cat "$PIDF"))"
  elif [ "$C_auto_mode" = 1 ]; then dk daemon 0 "Daemon" "deteksi otomatis ON tetapi daemon mati"
  else dk daemon 2 "Daemon" "tidur (deteksi otomatis OFF, aktif hanya saat sesi)"; fi
  if [ -f "$SESSION" ]; then dk session 2 "Sesi game" "aktif: $(session_get game) ($(frozen_count) app beku)"
  elif [ -s "$FROZEN" ]; then dk session 0 "Sisa freeze" "ada app beku tanpa sesi - tekan Pulihkan darurat"
  else dk session 1 "Sesi game" "tidak ada, tidak ada sisa freeze"; fi
  if [ -d "$LOCKD" ]; then
    lp=$(cat "$LOCKD/pid" 2>/dev/null)
    if [ -n "$lp" ] && kill -0 "$lp" 2>/dev/null; then dk lock 2 "Kunci sesi" "dipegang pid $lp (operasi sedang berjalan)"
    else rm -rf "$LOCKD"; dk lock 1 "Kunci sesi" "kunci basi dibersihkan"; fi
  else dk lock 1 "Kunci sesi" "bebas"; fi
  if [ "$DK_TEXT" = 1 ]; then
    echo "  Log peringatan terakhir:"
    [ -f "$LOG" ] && grep -E 'WARN|ERR|gagal|ditolak' "$LOG" | tail -n 6 | sed 's/^/    /'
    return 0
  fi
  printf '],"log":['
  first=1
  if [ -f "$LOG" ]; then
    grep -E 'WARN|ERR|gagal|ditolak' "$LOG" | tail -n 8 > "$STATE/.dlog.$$"
    while IFS= read -r t || [ -n "$t" ]; do
      [ $first = 1 ] && first=0 || printf ','
      printf '"%s"' "$(jesc "$t")"
    done < "$STATE/.dlog.$$"
    rm -f "$STATE/.dlog.$$"
  fi
  printf ']}\n'
}

c_preview() {
  local g="${1:-grimrf.preview.none}" mode p w first=1
  is_pkg "$g" || g="grimrf.preview.none"
  cfg_load
  mode="$C_freeze_mode"
  build_protected "$g" "$STATE/prev"
  build_targets "$mode" "$STATE/prev"
  running_pkgs > "$STATE/prev.running"
  grep -xF -f "$STATE/prev.running" "$STATE/prev.targets" > "$STATE/prev.trun" 2>/dev/null
  printf '{"game":"%s","mode":"%s","scope":"%s","targets":%s,"running":%s,"protected":[' \
    "$g" "$mode" "$C_freeze_scope" "$(pkg_array "$STATE/prev.targets")" "$(pkg_array "$STATE/prev.trun")"
  while IFS='|' read -r p w || [ -n "$p" ]; do
    [ "$p" = "grimrf.preview.none" ] && continue
    [ $first = 1 ] && first=0 || printf ','
    printf '{"pkg":"%s","why":"%s"}' "$p" "$w"
  done < "$STATE/prev.protected"
  printf ']}\n'
  rm -f "$STATE"/prev.*
}

# ---------- 15. Whitelist ----------------------------------------------------
c_wl_add() {
  local p n=0
  wlock; touch "$WL"
  for p in "$@"; do is_pkg "$p" && ! grep -qxF "$p" "$WL" && { echo "$p" >> "$WL"; n=$((n + 1)); }; done
  wunlock; log WL "tambah $*"; echo "OK $n app ditambahkan ke whitelist"
}
c_wl_del() {
  local p t="$WL.tmp.$$"
  wlock; touch "$WL"
  for p in "$@"; do grep -vxF "$p" "$WL" > "$t"; mv -f "$t" "$WL"; done
  wunlock; log WL "hapus $*"; echo "OK dihapus dari whitelist"
}

# ---------- 16. Lainnya -------------------------------------------------------
c_kill_bg() {
  local b a
  b=$(running_pkgs | wc -l | tr -d ' ')
  am kill-all >/dev/null 2>&1
  sleep 1
  a=$(running_pkgs | wc -l | tr -d ' ')
  log CLEAN "kill-all: $b -> $a proses app"
  echo "OK proses app: $b -> $a"
}

sync_all_game_flags() {
  local l
  rm -f "$STATE"/has_down.* 2>/dev/null
  [ -f "$GAMES" ] || return 0
  while IFS= read -r l || [ -n "$l" ]; do
    [ -z "$l" ] && continue
    game_parse "$l"
    [ -n "$G_pkg" ] && [ "$G_down" != off ] && [ -n "$G_down" ] && : > "$STATE/has_down.$G_pkg"
  done < "$GAMES"
}

c_boot() {
  log BOOT "re-ignite/boot (sdk $SDK, grimfox ${GRIMFOXVER:-?}, uid $(id -u 2>/dev/null))"
  wm_hard_reset
  sync_all_game_flags
  caps_refresh
  if [ ! -f "$STATE/.clean_142" ] || [ -f "$SESSION" ] || [ -s "$FROZEN" ] || [ -s "$TWEAKS" ]; then
    log BOOT "pembersihan & pemulihan layar/aplikasi otomatis"
    full_factory_restore >/dev/null
    : > "$STATE/.clean_142"
  fi
  apply_global_render
  cfg_load
  apply_daily
  { [ "$C_auto_mode" = 1 ] || [ "$C_daily_maint" = 1 ]; } && daemon_start >/dev/null
  # Keep-alive ping hanya dijalankan saat sesi game aktif agar tidak membebani CPU/baterai saat idle
  log_rotate
  echo "OK boot"
}

c_uninstall() {
  daemon_stop >/dev/null
  c_maint_stop >/dev/null
  full_factory_restore >/dev/null
  daily_revert
  rm -rf "$DATA"
  echo "OK bersih — layar, ikon & semua aplikasi dipulihkan ke kondisi awal"
}

c_status_text() {
  cfg_load
  echo "ZPERFOMANCE v$VERSION"
  echo "Android SDK $SDK | BusyBox: $([ "$GRF_BB" = 1 ] && echo ya || echo tidak) | uid $(id -u 2>/dev/null)"
  echo "Daemon      : $(daemon_running && echo AKTIF || echo mati) (deteksi otomatis: $([ "$C_auto_mode" = 1 ] && echo on || echo off))"
  if [ -f "$SESSION" ]; then
    echo "Sesi game   : AKTIF -> $(session_get game) (mode $(session_get mode))"
  else
    echo "Sesi game   : tidak ada"
  fi
  echo "Dibekukan   : $( [ -f "$FROZEN" ] && wc -l < "$FROZEN" | tr -d ' ' || echo 0) entri"
  echo "Renderer UI : ${C_hwui_renderer} (prop: $(getprop debug.hwui.renderer))"
  echo "Game terdaftar: $( [ -f "$GAMES" ] && grep -c . "$GAMES" || echo 0)"
}

usage() {
  cat <<EOF
grimrf $VERSION - ZPERFOMANCE (non-root)
  state                             snapshot JSON lengkap (dipakai WebUI)
  doctor [--text]                   diagnostik izin & lingkungan
  --state <perintah..>              jalankan perintah lalu cetak @@STATE@@ + snapshot
  status | status-json | info [--refresh] | config-json | games-json | wl-json
  set <key> <value>                 ubah konfigurasi (lihat config-json)
  game-add <pkg..> | game-del <pkg> | game-set <pkg> <driver|gmode|downscale|fps|hwui> <val>
  wl-add <pkg..> | wl-del <pkg..>   whitelist (tidak pernah dibekukan)
  launch <pkg>                      boost + freeze + buka game
  session-start <pkg> | session-stop | restore (darurat: unfreeze semua)
  preview [game]                    lihat target freeze & app terlindungi
  daemon-start | daemon-stop | apply-render | kill-bg | log | log-clear
  profile hemat|seimbang|maksimal   profil performa game
  daily-preset stock|halus|super    Mode Halus Harian (refresh, animasi, sentuh, phantom fix)
  daily-apply | daily-revert        terapkan ulang / kembalikan SEMUA nilai asli
  fps [pkg]                         ukur FPS, 1% low & jank nyata (SurfaceFlinger)
  maint trim|dexopt|all | maint-stop  perawatan: cache, TRIM, dexopt (latar belakang)
  backup | backup-restore | extra
EOF
}

# ---------- 17. Dispatch -----------------------------------------------------
main() {
  local emit=0 rc=0 g
  if [ "$1" = "--state" ]; then emit=1; shift; fi
  local c="$1"; [ $# -gt 0 ] && shift
  case "$c" in
    daemon) daemon_loop; return ;;
    maint-worker) maint_worker "$1"; return ;;
  esac
  trap 'unlock; wunlock' EXIT
  case "$c" in
    state)         out_state; return ;;
    doctor)        if [ "$1" = "--text" ]; then c_doctor text; else c_doctor; fi; return ;;
    status)        c_status_text ;;
    status-json)   out_status ;;
    info)          { [ "$1" = "--refresh" ] || [ ! -s "$CAPS" ]; } && caps_refresh; out_info ;;
    profile)       c_profile "$1" ;;
    daily-preset)  c_daily_preset "$1" ;;
    daily-apply)   apply_daily force; echo "OK Mode Halus Harian diterapkan" ;;
    daily-revert)  daily_revert; rm -f "$STATE/daily_preset"; echo "OK semua nilai asli dikembalikan" ;;
    fps)           c_fps "$1"; return ;;
    maint)         c_maint "$1" ;;
    maint-stop)    c_maint_stop ;;
    backup)        c_backup ;;
    backup-restore) c_backup_restore ;;
    extra)         out_extra; return ;;
    config-json)   out_config ;;
    games-json)    out_games ;;
    wl-json)       pkg_array "$WL"; echo ;;
    set)           c_set "$1" "$2" ;;
    game-add)      c_game_add "$@" ;;
    game-del)      c_game_del "$1" ;;
    game-set)      c_game_set "$1" "$2" "$3" ;;
    wl-add)        c_wl_add "$@" ;;
    wl-del)        c_wl_del "$@" ;;
    launch)        c_launch "$1" ;;
    session-start) if pkg_installed "$1"; then session_begin "$1" manual; daemon_start >/dev/null; session_deep; else echo "ERR $1 tidak terpasang"; false; fi ;;
    session-stop)  g=$(session_get game); session_end "dihentikan manual"; [ -n "$g" ] && echo "$g" > "$SNOOZE" ;;
    restore)       restore_all ;;
    preview)       c_preview "$1" ;;
    daemon-start)  daemon_start ;;
    daemon-stop)   daemon_stop ;;
    apply-render)  apply_global_render && echo "OK" ;;
    caps-refresh)  caps_refresh; echo "OK kemampuan device dipindai ulang" ;;
    kill-bg)       c_kill_bg ;;
    log)           [ -f "$LOG" ] && tail -n "${1:-250}" "$LOG" ;;
    log-clear)     : > "$LOG"; echo OK log dibersihkan ;;
    boot)          c_boot ;;
    uninstall)     c_uninstall ;;
    version)       echo "$VERSION" ;;
    help|-h|--help|"") usage ;;
    *) echo "ERR perintah tidak dikenal: $c"; usage; false ;;
  esac
  rc=$?
  if [ "$emit" = 1 ]; then echo "@@STATE@@"; out_state; fi
  return $rc
}

main "$@"
