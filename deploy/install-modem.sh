#!/bin/sh
# Runs on the modem from the payload that ../install.sh copies over SSH:
#   sh <payload>/install-modem.sh
# The payload is the repository's deploy/ directory: one folder per module.
# Environment (set by install.sh):
#   SA_LOGIN  0/1 to force SIMPLEADMIN_ENABLE_LOGIN, empty to keep it
#   SA_ESIM   0/1 to force SIMPLEADMIN_ENABLE_ESIM, empty to keep it
#   SA_COLOR  1 for ANSI colours (the caller's terminal), 0 for plain text
#   SA_ONLY_WWW  1 to install the web UI only (the "Web UI" section)
#   SA_UI     front-end the payload's www carries (nextjs/alpine), for the log
#
# Idempotent: every run converges to the same state, whatever an older
# install (deploy-*.sh, the 1.0.5 payload, the ADB .bat, by hand) left behind.
#
# Layout on the modem:
#   /WEBSERVER/www                   web UI; simpleadmin.conf values and
#                                    cgi-bin/credentials.txt survive updates
#   /data/simpleadmin/gui_toggle.key key of cgi-bin/gui_toggle, outside the
#                                    web root (httpd serves all of it)
#   /data/simpleadmin/{bin,lib}      diag_bridge, system_bridge, ra-guard, curl, jq, modem_config,
#                                    dropbearmulti (UBIFS usrfs, the root
#                                    filesystem has only a few MB free),
#                                    reached through /usr/bin
#   /etc/systemd/system/dropbear.service.d, /opt/scripts/dropbear
#                                    the firmware's SSH unit starts through
#                                    dropbear-start (firmware Dropbear as the
#                                    fallback) and keeps sessions on restart
#   /opt/scripts, /etc/init.d        TTL, watchdog, SIM profiles and crontab
#                                    scripts
#   /data/simpleadmin/watchdog       watchdog rate limits, SIM failover state
#   /data/simpleadmin/sim-profiles   per-SIM profiles (APN, TTL) by ICCID
#   /lib/systemd/system              units, enabled through /etc/systemd
#   /etc/udev, /sbin/ifconfig        persistent eth0/bridge0 MAC
#                                    (deploy/persistent-mac/README.md)
set -eu

SRC="$(cd "$(dirname "$0")" && pwd)"
SA_LOGIN="${SA_LOGIN:-}"
SA_ESIM="${SA_ESIM:-}"
SA_ONLY_WWW="${SA_ONLY_WWW:-0}"
SA_UI="${SA_UI:-nextjs}"
WEB=/WEBSERVER/www
BASE=/data/simpleadmin
GUI_KEY_FILE="$BASE/gui_toggle.key"
UNIT_DIR=/lib/systemd/system
UNITS="crontab ttl-override connection-watchdog euicc diag_bridge system_bridge ra-guard"
WARNINGS=0
REMOVED=0

# ---------------------------------------------------------------- output
if [ "${SA_COLOR:-0}" = 1 ]; then
  C_0='\033[0m' C_B='\033[1;36m' C_G='\033[32m' C_Y='\033[1;33m'
  C_R='\033[1;31m' C_D='\033[2m' C_W='\033[1m'
else
  C_0='' C_B='' C_G='' C_Y='' C_R='' C_D='' C_W=''
fi
say() { printf '%b\n' "$*"; }
section() { say ""; say "${C_B}━━━ $* ━━━${C_0}"; }
ok() { say "  ${C_G}✅ $*${C_0}"; }
info() { say "  ${C_D}·  $*${C_0}"; }
warn() { WARNINGS=$((WARNINGS + 1)); say "  ${C_Y}⚠️  $*${C_0}"; }
err() { WARNINGS=$((WARNINGS + 1)); say "  ${C_R}❌ $*${C_0}"; }
fail() { say "  ${C_R}❌ $*${C_0}"; say "${C_R}💥 Installation aborted${C_0}"; exit 1; }

# Copies a file next to its destination, then renames it into place; says
# whether anything changed.
install_file() {
  if [ -f "$3" ] && [ ! -L "$3" ] && cmp -s "$1" "$3" && \
     [ "$(stat -c %a "$3")" = "$2" ]; then
    info "📄 $3 unchanged"
    return
  fi
  cp "$1" "$3.new"
  chmod "$2" "$3.new"
  mv -f "$3.new" "$3"
  ok "📄 $3 installed (mode $2)"
}

# Points a symlink at a target, reporting what it replaced.
link() {
  if [ -L "$2" ] && [ "$(readlink "$2")" = "$1" ]; then
    info "🔗 $2 → $1 unchanged"
    return
  fi
  [ -e "$2" ] || [ -L "$2" ] && was=" (replaced a $( [ -L "$2" ] && echo link || echo file))" || was=""
  ln -sfn "$1" "$2"
  ok "🔗 $2 → $1$was"
}

# Removes leftovers, one line per path that was actually there.
remove() {
  for p in "$@"; do
    if [ -e "$p" ] || [ -L "$p" ]; then
      rm -rf "$p"
      REMOVED=$((REMOVED + 1))
      ok "🗑️  removed $p"
    fi
  done
}

# Rewrites KEY=... in a config file.
set_key() {
  sed -i "s|^$2=.*|$2=$3|" "$1"
}

conf_value() {
  sed -n "s/^$2=//p" "$1"
}

# SHA-512 crypt, exactly as cgi-bin/session_utils.sh does it, so the UI
# verifies what we write.
crypt_sha512() {
  if command -v openssl >/dev/null 2>&1; then
    printf '%s\n' "$1" | openssl passwd -6 -salt "$2" -stdin
  elif command -v cryptpw >/dev/null 2>&1; then
    printf '%s' "$1" | cryptpw -m sha512 -S "$2"
  else
    return 1
  fi
}

new_salt() {
  salt="$(openssl rand -base64 24 2>/dev/null | tr -dc 'A-Za-z0-9./' | cut -c1-16)"
  [ "${#salt}" -ge 16 ] || salt="$(hexdump -n 8 -v -e '/1 "%02x"' /dev/urandom)"
  printf '%s' "$salt"
}

# Hashes the passwords credentials.txt (username:role:password) still holds
# in plaintext; the UI would only do it at each account's next login. Every
# hash is checked against its own salt before the file is replaced, and no
# password is ever printed.
hash_credentials() {
  file="$1"
  plain=0
  : > "$file.tmp"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|'#'*) printf '%s\n' "$line" >> "$file.tmp"; continue ;;
    esac
    user="${line%%:*}"
    rest="${line#*:}"
    role="${rest%%:*}"
    pw="${rest#*:}"
    case "$pw" in
      '$6$'*) printf '%s\n' "$line" >> "$file.tmp"; continue ;;
    esac
    salt="$(new_salt)"
    hashed="$(crypt_sha512 "$pw" "$salt" 2>/dev/null || true)"
    case "$hashed" in
      '$6$'*) ;;
      *) rm -f "$file.tmp"; warn "🔑 cannot hash passwords here: left as they are (hashed at next login)"; return 0 ;;
    esac
    if [ "$(crypt_sha512 "$pw" "$salt")" != "$hashed" ]; then
      rm -f "$file.tmp"
      warn "🔑 password hash check failed: credentials.txt left as it is"
      return 0
    fi
    printf '%s:%s:%s\n' "$user" "$role" "$hashed" >> "$file.tmp"
    plain=$((plain + 1))
    info "🔑 $user: plaintext password hashed"
  done < "$file"
  if [ "$plain" = 0 ]; then
    rm -f "$file.tmp"
    info "🔑 all passwords already hashed"
    return 0
  fi
  chmod "$(stat -c %a "$file")" "$file.tmp"
  mv -f "$file.tmp" "$file"
  ok "🔑 $plain plaintext password(s) converted to SHA-512 crypt"
}

# Enables or disables a unit and checks that it took: a unit that is not
# enabled silently stops at the next reboot.
unit_state() {
  if [ "$2" = on ]; then
    systemctl enable "$1" >/dev/null 2>&1 || true
    [ "$(systemctl is-enabled "$1" 2>/dev/null)" = enabled ] || fail "cannot enable $1"
    ok "🔌 $1 enabled at boot"
  else
    systemctl disable "$1" >/dev/null 2>&1 || true
    systemctl stop "$1" 2>/dev/null || true
    [ "$(systemctl is-enabled "$1" 2>/dev/null)" != enabled ] || fail "cannot disable $1"
    info "⏸️  $1 disabled and stopped"
  fi
}

# Restarts a unit and reports the state it settles in.
restart() {
  systemctl restart "$1" 2>/dev/null || true
  state="$(systemctl is-active "$1" 2>/dev/null || true)"
  if [ "$state" = active ]; then
    ok "▶️  $1 running"
  else
    systemctl status "$1" --no-pager 2>&1 | tail -5 | sed 's/^/       /'
    fail "$1 is $state"
  fi
}

say "${C_W}🛠️  SimpleAdmin installer on $(uname -n), payload $SRC${C_0}"

# ---------------------------------------------------------------- legacy
if [ "$SA_ONLY_WWW" != 1 ]; then
section "🧹 Leftovers of older installs"
# Binaries and the Tailscale payload, now in /data or downloaded on demand;
# qdiagmon-dci from a 1.0.6 beta; the TTL value lives in /persist/ttlvalue;
# a bridge unit in /etc would shadow the one in /lib.
remove /opt/simpleadmin /opt/scripts/diag /opt/scripts/ttl/ttlvalue \
  /etc/systemd/system/diag_bridge.service
# Hand-made wants links: "systemctl disable" (used by the UI for the
# watchdog and eSIM) only removes the ones in /etc, so these would keep a
# disabled unit starting at boot. unit_state() recreates the right ones.
for u in $UNITS; do
  remove "$UNIT_DIR/multi-user.target.wants/$u.service"
done
# Systemd version of the MAC fix, superseded by the ifconfig wrapper.
if [ -e /etc/systemd/system/set-bridge0-mac.service ]; then
  systemctl disable set-bridge0-mac.service 2>/dev/null || true
fi
remove /etc/systemd/system/set-bridge0-mac.service \
  /etc/systemd/system/multi-user.target.wants/set-bridge0-mac.service \
  /etc/udev/scripts/set-bridge0-mac.sh
[ "$REMOVED" = 0 ] && ok "nothing left behind"
fi

# ---------------------------------------------------------------- web UI
section "🌐 Web UI"
# A swap interrupted by an earlier run.
remove "$WEB.new" "$WEB.old"
cp -R "$SRC/www" "$WEB.new"
info "📦 new tree staged in $WEB.new"
conf="$WEB.new/config/simpleadmin.conf"
# The key of cgi-bin/gui_toggle used to be SIMPLEADMIN_GUI_TOGGLE_KEY in
# simpleadmin.conf, which busybox httpd serves to anyone: it now lives in
# $GUI_KEY_FILE, outside the web root. A key still set in the modem's
# configuration (or in the payload's) moves there, unless the file already
# holds one, and the line never reaches the new web root. The value is read
# the way the CGIs read it, by sourcing the file.
for f in "$WEB/config/simpleadmin.conf" "$conf"; do
  [ -f "$f" ] || continue
  toggle_key="$(sh -c '. "$1" >/dev/null 2>&1; printf "%s" "${SIMPLEADMIN_GUI_TOGGLE_KEY:-}"' \
    sh "$f")" || toggle_key=""
  [ -n "$toggle_key" ] || continue
  if [ -s "$GUI_KEY_FILE" ]; then
    info "🗝️  GUI toggle key of $f dropped: $GUI_KEY_FILE already holds one"
  else
    mkdir -p "$BASE"
    (umask 077 && printf '%s\n' "$toggle_key" > "$GUI_KEY_FILE.new")
    mv -f "$GUI_KEY_FILE.new" "$GUI_KEY_FILE"
    ok "🗝️  GUI toggle key moved from simpleadmin.conf to $GUI_KEY_FILE"
  fi
done
toggle_key=""
sed -i '/^SIMPLEADMIN_GUI_TOGGLE_KEY=/d' "$conf"
if [ -s "$GUI_KEY_FILE" ]; then
  chmod 600 "$GUI_KEY_FILE"
  ok "🗝️  GUI toggle key set ($GUI_KEY_FILE)"
else
  info "🗝️  no GUI toggle key: cgi-bin/gui_toggle is off"
fi
if [ -f "$WEB/config/simpleadmin.conf" ]; then
  # Keep the values already set on this modem for every key the new file
  # still has; new keys get the shipped default. Values go through ENVIRON:
  # awk -v would decode backslash escapes in them.
  kept=0
  for line in $(grep -E '^[A-Z_]+=' "$WEB/config/simpleadmin.conf" | sed 's/=.*//'); do
    key="$line"
    # Moved to $GUI_KEY_FILE above.
    [ "$key" = SIMPLEADMIN_GUI_TOGGLE_KEY ] && continue
    if grep -q "^$key=" "$conf"; then
      K="$key" V="$(sed -n "s/^$key=//p" "$WEB/config/simpleadmin.conf" | head -1)" awk \
        'index($0, ENVIRON["K"] "=") == 1 { print ENVIRON["K"] "=" ENVIRON["V"]; next } { print }' \
        "$conf" > "$conf.tmp"
      mv -f "$conf.tmp" "$conf"
      kept=$((kept + 1))
    else
      info "⚙️  $key dropped (no longer in simpleadmin.conf)"
    fi
  done
  ok "⚙️  kept $kept existing simpleadmin.conf values"
else
  info "⚙️  no previous simpleadmin.conf: shipped defaults"
fi
if [ -n "$SA_LOGIN" ]; then
  set_key "$conf" SIMPLEADMIN_ENABLE_LOGIN "$SA_LOGIN"
  ok "🔐 login forced to $SA_LOGIN"
fi
if [ -n "$SA_ESIM" ]; then
  set_key "$conf" SIMPLEADMIN_ENABLE_ESIM "$SA_ESIM"
  ok "📶 eSIM forced to $SA_ESIM"
fi
chmod -R 755 "$WEB.new"
# After the chmod: the existing file keeps its own mode.
if [ -f "$WEB/cgi-bin/credentials.txt" ]; then
  cp -p "$WEB/cgi-bin/credentials.txt" "$WEB.new/cgi-bin/credentials.txt"
  ok "🔑 kept the existing credentials.txt"
else
  info "🔑 no previous credentials.txt: shipped default"
fi
hash_credentials "$WEB.new/cgi-bin/credentials.txt"

# Swap with the old tree kept aside until the server is back: whatever
# happens, the modem is left serving a complete UI.
trap 'systemctl start qcmap_httpd.service 2>/dev/null' EXIT
info "⏹️  stopping qcmap_httpd"
systemctl stop qcmap_httpd.service
[ -d "$WEB" ] && mv "$WEB" "$WEB.old"
if ! mv "$WEB.new" "$WEB" || ! systemctl start qcmap_httpd.service; then
  systemctl stop qcmap_httpd.service 2>/dev/null || true
  if [ -d "$WEB.old" ]; then
    rm -rf "$WEB"
    mv "$WEB.old" "$WEB"
  fi
  systemctl start qcmap_httpd.service 2>/dev/null || true
  fail "web UI swap failed, previous UI restored"
fi
trap - EXIT
rm -rf "$WEB.old"
systemctl is-active qcmap_httpd.service >/dev/null || fail "qcmap_httpd is not running"
conf="$WEB/config/simpleadmin.conf"
ok "▶️  qcmap_httpd running"
ok "🌐 $(cat "$WEB/VERSION" 2>/dev/null) ($SA_UI front-end) in $WEB" \
  "(login $(conf_value "$conf" SIMPLEADMIN_ENABLE_LOGIN), eSIM $(conf_value "$conf" SIMPLEADMIN_ENABLE_ESIM))"

if [ "$SA_ONLY_WWW" = 1 ]; then
  section "📋 Summary"
  sync
  say "  $(printf '%-22s' "qcmap_httpd") $(systemctl is-active qcmap_httpd 2>/dev/null || true)"
  say "  $(printf '%-22s' "rootfs free") $(df -k / | awk 'NR==2 {printf "%.1f MB", $4/1024}')"
  say ""
  if [ "$WARNINGS" = 0 ]; then
    say "${C_G}🎉 SimpleAdmin web UI installed (--onlywww)${C_0}"
  else
    say "${C_Y}🎉 SimpleAdmin web UI installed with $WARNINGS warning(s): see above${C_0}"
  fi
  exit 0
fi

# ---------------------------------------------------------------- binaries
section "📦 Tools in $BASE"
mkdir -p "$BASE/bin" "$BASE/lib"

# Wrapper so a bundled binary finds its own libraries first without
# replacing the firmware's copies in /usr/lib (libcurl.so.4 4.5.0).
write_wrapper() {
  cat > "/usr/bin/$1.new" <<WRAP
#!/bin/sh
LD_LIBRARY_PATH="$BASE/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}" exec "$BASE/bin/$1" "\$@"
WRAP
  chmod 755 "/usr/bin/$1.new"
  if cmp -s "/usr/bin/$1.new" "/usr/bin/$1"; then
    rm -f "/usr/bin/$1.new"
    info "🔗 /usr/bin/$1 wrapper unchanged"
  else
    mv -f "/usr/bin/$1.new" "/usr/bin/$1"
    ok "🔗 /usr/bin/$1 wrapper installed"
  fi
}

install_file "$SRC/curl/bin/curl" 755 "$BASE/bin/curl"
install_file "$SRC/curl/lib/libcurl.so.4.7.0" 755 "$BASE/lib/libcurl.so.4.7.0"
link libcurl.so.4.7.0 "$BASE/lib/libcurl.so.4"
write_wrapper curl
/usr/bin/curl --version >/dev/null 2>&1 || fail "curl does not run"
ok "🧪 $(/usr/bin/curl --version | head -1 | cut -d' ' -f1-2) runs"

install_file "$SRC/jq/bin/jq" 755 "$BASE/bin/jq"
install_file "$SRC/jq/lib/libjq.so.1.0.4" 755 "$BASE/lib/libjq.so.1.0.4"
link libjq.so.1.0.4 "$BASE/lib/libjq.so.1"
write_wrapper jq
echo '{"ok":true}' | /usr/bin/jq -e .ok >/dev/null 2>&1 || fail "jq does not run"
ok "🧪 $(/usr/bin/jq --version) runs"

# Interactive configuration CLI (stich86), run by name from a console. The
# copy the firmware image put in /usr/sbin becomes a link too, so nothing
# older shadows it in PATH.
install_file "$SRC/modem-config/scripts/modem_config" 755 "$BASE/bin/modem_config"
link "$BASE/bin/modem_config" /usr/bin/modem_config
link "$BASE/bin/modem_config" /usr/sbin/modem_config

# ---------------------------------------------------------------- scripts
section "🧩 System scripts and units"
mkdir -p /opt/scripts/ttl /opt/scripts/watchdog /etc/init.d
install_file "$SRC/ttl/scripts/ttl-override" 755 /opt/scripts/ttl/ttl-override
install_file "$SRC/watchdog/scripts/connection-watchdog" 755 /opt/scripts/watchdog/connection-watchdog
install_file "$SRC/crontab/init.d/crontab" 755 /etc/init.d/crontab
# The UI writes the watchdog configuration: only install the default once.
# A file from before the recovery tiers keeps working as it is (WD_ACTION
# cfun: radio restarts then reboot; reboot: reboot only) until the UI saves.
if [ -f /opt/scripts/Watchdog ]; then
  if grep -q '^WD_TIER[1-4]_ENABLED=' /opt/scripts/Watchdog; then
    info "⚙️  /opt/scripts/Watchdog kept (written by the UI)"
  else
    info "⚙️  /opt/scripts/Watchdog kept: no recovery tiers yet, WD_ACTION applies until the UI saves"
  fi
else
  install_file "$SRC/watchdog/config/Watchdog" 644 /opt/scripts/Watchdog
fi
install_file "$SRC/crontab/systemd/crontab.service" 644 "$UNIT_DIR/crontab.service"
install_file "$SRC/ttl/systemd/ttl-override.service" 644 "$UNIT_DIR/ttl-override.service"
install_file "$SRC/watchdog/systemd/connection-watchdog.service" 644 \
  "$UNIT_DIR/connection-watchdog.service"
# Watchdog rate limits and SIM failover state, kept across reboots.
mkdir -p "$BASE/watchdog"
install_file "$SRC/euicc/systemd/euicc.service" 644 "$UNIT_DIR/euicc.service"
mkdir -p /opt/scripts/dhcp-guard
install_file "$SRC/dhcp-guard/scripts/dhcp-guard" 755 /opt/scripts/dhcp-guard/dhcp-guard
install_file "$SRC/dhcp-guard/systemd/dhcp-guard.service" 644 "$UNIT_DIR/dhcp-guard.service"
install_file "$SRC/dhcp-guard/systemd/dhcp-guard.timer" 644 "$UNIT_DIR/dhcp-guard.timer"
# Per-SIM profiles (APN, TTL), applied when the active SIM changes; the
# profiles the UI saves stay in /data/simpleadmin/sim-profiles.
mkdir -p /opt/scripts/sim-profiles "$BASE/sim-profiles"
install_file "$SRC/sim-profiles/scripts/sim-profiles" 755 /opt/scripts/sim-profiles/sim-profiles
install_file "$SRC/sim-profiles/systemd/sim-profiles.service" 644 "$UNIT_DIR/sim-profiles.service"
install_file "$SRC/sim-profiles/systemd/sim-profiles.timer" 644 "$UNIT_DIR/sim-profiles.timer"

# ---------------------------------------------------------------- MAC
# eth0 and bridge0 get <EarlyEthMACAddr> instead of a random MAC per boot:
# a udev rule pins eth0, a /sbin/ifconfig wrapper rewrites QCMAP's
# "ifconfig bridge0 hw ether <random>". Applies at the next boot.
section "🔒 Persistent MAC (eth0, bridge0)"
M="$SRC/persistent-mac"
mkdir -p /etc/udev/rules.d /etc/udev/scripts
install_file "$M/udev/98-eth0-fixed-mac.rules" 644 /etc/udev/rules.d/98-eth0-fixed-mac.rules
install_file "$M/scripts/set-eth0-mac.sh" 755 /etc/udev/scripts/set-eth0-mac.sh
# Keep the firmware's ifconfig once, and never save our own wrapper as it.
if [ -e /sbin/ifconfig.real ] || [ -L /sbin/ifconfig.real ]; then
  info "💾 /sbin/ifconfig.real already holds the firmware's ifconfig"
elif grep -q 'ifconfig-wrapper' /sbin/ifconfig 2>/dev/null; then
  warn "/sbin/ifconfig is our wrapper but /sbin/ifconfig.real is missing"
else
  cp -a /sbin/ifconfig /sbin/ifconfig.real
  ok "💾 firmware ifconfig saved as /sbin/ifconfig.real"
fi
install_file "$M/scripts/ifconfig-wrapper.sh" 755 /sbin/ifconfig
/sbin/ifconfig lo >/dev/null 2>&1 || fail "the /sbin/ifconfig wrapper does not run"
ok "🧪 /sbin/ifconfig wrapper runs"
mac="$(sed -n 's/.*<EarlyEthMACAddr>\([0-9a-fA-F:]*\)<.*/\1/p' /etc/data/mobileap_cfg.xml)"
now="$(cat /sys/class/net/eth0/address)"
if [ "$(echo "$mac" | tr A-F a-f)" = "$now" ]; then
  ok "🏷️  eth0 already on $mac"
else
  info "🏷️  eth0 is $now, becomes $mac at the next reboot"
fi

# ---------------------------------------------------------------- bridges
# diag_bridge (radio metrics from /dev/diag, port 9001) and system_bridge
# (QMI modem data, system status, connectivity, port 9002). Each is
# installed only with a binary that runs on this modem: the new one from the
# payload or, without it, the one already here. Otherwise its unit goes too,
# rather than a service failing and restarting forever. Not fatal.
install_daemon() {
  d="$1"
  section "📡 $d"
  how=""
  new="$SRC/$d/bin/$d"
  if [ -f "$new" ]; then
    if "$new" -h >/dev/null 2>&1; then
      how=new
      info "🧪 payload binary runs ($(cat "$SRC/$d/$d.version" 2>/dev/null || echo unknown))"
    else
      err "the $d in the payload does not run on this modem"
    fi
  else
    err "no $d in the payload (link not resolved on the workstation)"
  fi
  if [ -z "$how" ] && [ -x "$BASE/bin/$d" ] && "$BASE/bin/$d" -h >/dev/null 2>&1; then
    how=installed
    warn "keeping the $d already installed ($(cat "$BASE/$d.version" 2>/dev/null || echo unknown))"
  fi
  if [ -n "$how" ]; then
    install_file "$SRC/$d/systemd/$d.service" 644 "$UNIT_DIR/$d.service"
    systemctl daemon-reload
    if [ "$how" = new ]; then
      systemctl stop "$d" 2>/dev/null || true
      install_file "$new" 755 "$BASE/bin/$d"
      install_file "$SRC/$d/$d.version" 644 "$BASE/$d.version"
    fi
    link "$BASE/bin/$d" "/usr/bin/$d"
    unit_state "$d" on
    restart "$d"
  else
    err "$d not installed: what it provides stays off"
    if [ -e "$UNIT_DIR/$d.service" ]; then
      systemctl disable "$d" >/dev/null 2>&1 || true
      systemctl stop "$d" 2>/dev/null || true
    fi
    remove "$UNIT_DIR/$d.service" "/usr/bin/$d" "$BASE/bin/$d" "$BASE/$d.version"
  fi
}
install_daemon diag_bridge
install_daemon system_bridge
# system_bridge's old rmnet_ipa0 counter: diag_bridge keeps data used now.
remove "$BASE/data_usage" "$BASE/data_usage.tmp"
# Deprecates old IPv6 prefixes and routers on the LAN after the mobile
# network hands out a new prefix (deploy/ra-guard/src/ra-guard.c).
install_daemon ra-guard
# Multicast snooping off on the LAN bridge from the moment QCMAP creates it:
# with it on, neighbor solicitations never reach the LAN (see the rule).
mkdir -p /etc/udev/rules.d
install_file "$SRC/ra-guard/udev/99-bridge-no-snooping.rules" 644 \
  /etc/udev/rules.d/99-bridge-no-snooping.rules
udevadm control --reload 2>/dev/null || true
if [ -w /sys/class/net/bridge0/bridge/multicast_snooping ]; then
  echo 0 > /sys/class/net/bridge0/bridge/multicast_snooping
  ok "📣 multicast snooping off on bridge0"
fi

# ---------------------------------------------------------------- AT client
# system_bridge is also the serialized AT client: /usr/bin/atcli_smd8 links
# to it (the firmware's client is kept once as atcli_smd8.real), so the
# CGIs, modem_config and the watchdog all share one lock on the AT channel
# instead of interleaving and reading each other's answers.
section "📟 AT client"
if [ -x "$BASE/bin/system_bridge" ]; then
  if [ -e /usr/bin/atcli_smd8.real ] || [ -L /usr/bin/atcli_smd8.real ]; then
    info "💾 /usr/bin/atcli_smd8.real already holds the firmware's client"
  elif [ -f /usr/bin/atcli_smd8 ] && [ ! -L /usr/bin/atcli_smd8 ]; then
    cp -a /usr/bin/atcli_smd8 /usr/bin/atcli_smd8.real
    ok "💾 firmware client saved as /usr/bin/atcli_smd8.real"
  fi
  link "$BASE/bin/system_bridge" /usr/bin/atcli_smd8
  if /usr/bin/atcli_smd8 -V 2>/dev/null | grep -q system_bridge &&
     /usr/bin/atcli_smd8 -t 5 AT 2>/dev/null | tr -d '\r' | grep -qx OK; then
    ok "🧪 atcli_smd8 AT answers OK"
  else
    err "the serialized client does not answer: firmware client restored"
    [ -e /usr/bin/atcli_smd8.real ] && install_file /usr/bin/atcli_smd8.real 755 /usr/bin/atcli_smd8
  fi
elif [ -e /usr/bin/atcli_smd8.real ]; then
  install_file /usr/bin/atcli_smd8.real 755 /usr/bin/atcli_smd8
  warn "no system_bridge: firmware AT client restored"
fi

# ---------------------------------------------------------------- SSH
# Dropbear from deploy/dropbear/build.sh replaces the firmware's 2020.80
# through the /usr/bin links. The firmware's /usr/bin/dropbearmulti, unit
# and init script are left in place; a drop-in starts the server through
# dropbear-start, which falls back to the firmware's Dropbear, and keeps the
# open sessions across a restart. A build is linked only once it has run as
# a server, and the links go back to the firmware's when it does not serve
# port 22.
section "🔐 SSH server"
DB_FW=/usr/bin/dropbearmulti
DB="$BASE/bin/dropbearmulti"
DB_LINKS="dropbear dbclient dropbearkey scp"
db_point() {
  for p in $DB_LINKS; do
    link "$1" "/usr/bin/$p"
  done
}
# Executable of the running listener ("<path> (deleted)" once replaced),
# empty when there is none.
db_running() {
  readlink "/proc/$(cat /var/run/dropbear.pid 2>/dev/null)/exe" 2>/dev/null || true
}
# Port 22 is served by executable $1.
db_up() {
  sleep 2
  netstat -ltn 2>/dev/null | grep -q ':22 ' && [ "$(db_running)" = "$1" ]
}
# Runs $1 as a server for a second, with the firmware's options and host
# keys, on a loopback port: what -V alone does not prove.
db_probe() {
  pidf=/tmp/dropbear-probe.pid
  rm -f "$pidf"
  "$1" dropbear -P "$pidf" -R -p 127.0.0.1:2222 >/dev/null 2>&1 || return 1
  sleep 1
  rc=1
  netstat -ltn 2>/dev/null | grep -q '127.0.0.1:2222 ' && rc=0
  kill "$(cat "$pidf" 2>/dev/null)" 2>/dev/null || true
  rm -f "$pidf"
  return "$rc"
}
db_version() {
  "$1" dropbear -V 2>&1 | head -1
}
mkdir -p /opt/scripts/dropbear /etc/systemd/system/dropbear.service.d
install_file "$SRC/dropbear/scripts/dropbear-start" 755 \
  /opt/scripts/dropbear/dropbear-start
install_file "$SRC/dropbear/systemd/dropbear.service.d/simpleadmin.conf" 644 \
  /etc/systemd/system/dropbear.service.d/simpleadmin.conf
systemctl daemon-reload
new="$SRC/dropbear/bin/dropbearmulti"
if [ -f "$new" ]; then
  if db_version "$new" | grep -q '^Dropbear' && db_probe "$new"; then
    info "🧪 payload server starts ($(db_version "$new"))"
    install_file "$new" 755 "$DB"
  else
    err "the dropbearmulti in the payload does not run as a server on this modem"
  fi
fi
before="$(db_running)"
if [ -x "$DB" ] && db_probe "$DB"; then
  db_point "$DB"
  if [ "$before" = "$DB" ]; then
    info "🔐 $(db_version "$DB") already serving port 22"
  else
    systemctl restart dropbear 2>/dev/null || true
    if db_up "$DB"; then
      ok "🔐 $(db_version "$DB") on port 22 (was ${before:-none})"
    else
      err "the new SSH server did not come up: back to the firmware's"
      db_point "$DB_FW"
      systemctl restart dropbear 2>/dev/null || true
      db_up "$DB_FW" && ok "🔐 firmware $(db_version "$DB_FW") on port 22" ||
        err "no SSH server on port 22: reach the modem through adb"
    fi
  fi
else
  if [ -e "$DB" ]; then
    err "$DB does not run as a server: the firmware's Dropbear takes over"
  else
    warn "no Dropbear build: the firmware's $(db_version "$DB_FW") stays"
  fi
  db_point "$DB_FW"
  if [ "$before" != "$DB_FW" ]; then
    systemctl restart dropbear 2>/dev/null || true
    db_up "$DB_FW" && ok "🔐 firmware $(db_version "$DB_FW") on port 22" ||
      err "no SSH server on port 22: reach the modem through adb"
  fi
fi

# ---------------------------------------------------------------- services
section "▶️  Services"
systemctl daemon-reload
info "🔄 systemd reloaded"
unit_state crontab on
restart crontab
# Stale IP passthrough entries in the QCMAP DHCP server (see the script).
/opt/scripts/dhcp-guard/dhcp-guard | sed 's/^/  /' || warn "dhcp-guard failed"
unit_state dhcp-guard.timer on
restart dhcp-guard.timer
# Every 30 s: a new ICCID gets its profile (sim-profiles check).
unit_state sim-profiles.timer on
restart sim-profiles.timer
info "🪪 $(ls "$BASE/sim-profiles" 2>/dev/null | grep -c '\.conf$') SIM profile(s) in $BASE/sim-profiles"
unit_state ttl-override on
# Oneshot: re-applies the TTL rules from /persist/ttlvalue.
ttl="$(cat /persist/ttlvalue 2>/dev/null || echo 0)"
/opt/scripts/ttl/ttl-override restart >/dev/null
if [ "$ttl" = 0 ]; then
  info "⏱️  TTL override off (/persist/ttlvalue = 0)"
else
  ok "⏱️  TTL override applied: $ttl"
fi

# Same rules as the UI (cgi-bin/connection_watchdog, cgi-bin/toggle_esim):
# each optional service runs exactly when its configuration enables it.
if grep -q '^WD_ENABLED="\{0,1\}1"\{0,1\}$' /opt/scripts/Watchdog; then
  info "🐕 watchdog enabled in /opt/scripts/Watchdog"
  unit_state connection-watchdog on
  restart connection-watchdog
else
  info "🐕 watchdog disabled in /opt/scripts/Watchdog"
  unit_state connection-watchdog off
fi
if [ "$(conf_value "$conf" SIMPLEADMIN_ENABLE_ESIM)" = 1 ] && [ ! -x /home/root/euicc-sd-client ]; then
  # Same rule as cgi-bin/toggle_esim: no client, no service.
  warn "eSIM enabled in simpleadmin.conf but /home/root/euicc-sd-client is missing: euicc left off (docs/Enable_New_feature.md)"
  unit_state euicc off
elif [ "$(conf_value "$conf" SIMPLEADMIN_ENABLE_ESIM)" = 1 ]; then
  info "📶 eSIM enabled in simpleadmin.conf"
  unit_state euicc on
  systemctl restart euicc 2>/dev/null || true
  info "▶️  euicc $(systemctl is-active euicc 2>/dev/null || true)"
else
  info "📶 eSIM disabled in simpleadmin.conf"
  unit_state euicc off
fi

# ---------------------------------------------------------------- summary
section "📋 Summary"
# Flush to flash: the files are on disk before we say so, and UBIFS reports
# the real free space only after write-back.
sync
for u in qcmap_httpd dropbear crontab dhcp-guard.timer sim-profiles.timer ttl-override connection-watchdog euicc diag_bridge system_bridge ra-guard; do
  en="$(systemctl is-enabled "$u" 2>/dev/null || true)"
  say "  $(printf '%-22s' "$u") $(printf '%-9s' "${en:--}") $(systemctl is-active "$u" 2>/dev/null || true)"
done
say "  $(printf '%-22s' "rootfs free") $(df -k / | awk 'NR==2 {printf "%.1f MB", $4/1024}')"
say "  $(printf '%-22s' "/data free") $(df -k /data | awk 'NR==2 {printf "%.1f MB", $4/1024}')"
say ""
if [ "$WARNINGS" = 0 ]; then
  say "${C_G}🎉 SimpleAdmin installed${C_0}"
else
  say "${C_Y}🎉 SimpleAdmin installed with $WARNINGS warning(s): see above${C_0}"
fi
