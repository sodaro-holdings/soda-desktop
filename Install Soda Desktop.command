#!/bin/bash
# Installs Soda Desktop and makes it open full screen every time you log in.
#  • copies the runtime to ~/Library/Application Support/SodaDesktop
#    (outside ~/Documents, so background jobs aren't blocked by macOS privacy rules)
#  • registers two LaunchAgents: the local service (always on) and the
#    full-screen window (once per login)
# Re-run any time to update after editing files in this folder.
# Optional: pass --profile <matchString> (e.g. --profile arm64-32gb or --profile x86_64-8gb)
# to explicitly apply a saved device config from device-configs/<matchString>.json.
set -euo pipefail
SRC="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/Library/Application Support/SodaDesktop"
LA="$HOME/Library/LaunchAgents"
LOGS="$HOME/Library/Logs/SodaDesktop"
PORT=8787
GUI="gui/$(id -u)"

FORCE_PROFILE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --profile) FORCE_PROFILE="${2:-}"; shift 2 ;;
    --profile=*) FORCE_PROFILE="${1#*=}"; shift ;;
    *) shift ;;
  esac
done

ARCH="$(uname -m)"
MEM_BYTES="$(sysctl -n hw.memsize 2>/dev/null || echo 0)"
MEM_GB=$(( MEM_BYTES / 1073741824 ))
if [ "$MEM_GB" -ge 24 ]; then
  TIER="32gb"
elif [ "$MEM_GB" -ge 12 ]; then
  TIER="16gb"
else
  TIER="8gb"
fi
MATCH_STR="${FORCE_PROFILE:-${ARCH}-${TIER}}"

echo "▶ Installing Soda Desktop from: $SRC"
echo "▶ Device match string: $MATCH_STR (${ARCH}, ${MEM_GB} GB RAM)"
mkdir -p "$DEST" "$DEST/device-configs" "$LA" "$LOGS"
cp "$SRC/launcher.pl" "$SRC/ai_backend.pl" "$SRC/index.html" "$SRC/ai-os.css" "$SRC/ai-os.js" "$SRC/open-ui.sh" "$DEST/"
if [ -d "$SRC/device-configs" ]; then
  cp "$SRC/device-configs/"*.json "$DEST/device-configs/" 2>/dev/null || true
fi
chmod 755 "$DEST/launcher.pl" "$DEST/open-ui.sh"
chmod 644 "$DEST/ai_backend.pl" "$DEST/index.html" "$DEST/ai-os.css" "$DEST/ai-os.js" "$DEST/device-configs/"*.json 2>/dev/null || true

if ! /usr/bin/perl -c "$DEST/ai_backend.pl" >/dev/null 2>&1; then
  echo "✖ ai_backend.pl failed its syntax check:"; /usr/bin/perl -c "$DEST/ai_backend.pl"; exit 1
fi
if ! /usr/bin/perl -c "$DEST/launcher.pl" >/dev/null 2>&1; then
  echo "✖ launcher.pl failed its syntax check:"; /usr/bin/perl -c "$DEST/launcher.pl"; exit 1
fi

PROFILE_JSON="$DEST/device-configs/${MATCH_STR}.json"
if [ -f "$PROFILE_JSON" ]; then
  /usr/bin/perl -MJSON::PP -e '
    my ($cfg_file, $prof_file, $match, $force) = @ARGV;
    my $j = JSON::PP->new->utf8->canonical->pretty;
    open my $pf, "<:raw", $prof_file or exit 0; local $/; my $prof = $j->decode(<$pf>); close $pf;
    my $cfg = {};
    if (-f $cfg_file) {
      open my $cf, "<:raw", $cfg_file or exit 0; my $raw = <$cf>; close $cf;
      $cfg = eval { $j->decode($raw) } || {};
    }
    my $needs_apply = $force || !(-f $cfg_file) || (($cfg->{deviceMatch} // "") ne $match);
    exit 0 unless $needs_apply;
    $cfg->{deviceMatch} = $match;
    for my $sec (qw(ollama hermes)) {
      next unless ref $prof->{$sec} eq "HASH";
      $cfg->{$sec} = {} unless ref $cfg->{$sec} eq "HASH";
      for my $k (keys %{ $prof->{$sec} }) {
        $cfg->{$sec}{$k} = $prof->{$sec}{$k};
      }
    }
    open my $out, ">:raw", "$cfg_file.tmp" or die $!;
    print $out $j->encode($cfg);
    close $out;
    chmod 0600, "$cfg_file.tmp";
    rename "$cfg_file.tmp", $cfg_file;
    print "✔ Applied device profile: $match ($prof->{label})\n";
  ' "$DEST/ai-os-config.json" "$PROFILE_JSON" "$MATCH_STR" "$([ -n "$FORCE_PROFILE" ] && echo 1 || echo 0)"
fi

write_plist() {   # label keepalive extra-xml program-args...
  local label="$1" keep="$2" extra="$3"; shift 3
  local f="$LA/$label.plist" short="${label##*.}"
  {
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    echo '<plist version="1.0"><dict>'
    echo "  <key>Label</key><string>$label</string>"
    echo '  <key>ProgramArguments</key><array>'
    for a in "$@"; do echo "    <string>$a</string>"; done
    echo '  </array>'
    echo '  <key>RunAtLoad</key><true/>'
    echo "  <key>KeepAlive</key><$keep/>"
    echo '  <key>LimitLoadToSessionType</key><string>Aqua</string>'
    echo "  <key>EnvironmentVariables</key><dict><key>SD_PORT</key><string>$PORT</string></dict>"
    echo "  <key>StandardOutPath</key><string>$LOGS/$short.log</string>"
    echo "  <key>StandardErrorPath</key><string>$LOGS/$short.log</string>"
    if [ -n "$extra" ]; then echo "  $extra"; fi
    echo '</dict></plist>'
  } > "$f"
  /usr/bin/plutil -lint "$f" >/dev/null
}

# Remove the previous "AI Launcher" install, if present.
for L in com.sodaro.ailauncher.server com.sodaro.ailauncher.ui; do
  launchctl bootout "$GUI/$L" 2>/dev/null || true
  rm -f "$LA/$L.plist"
done
pkill -f "AILauncher/browser-profile" 2>/dev/null || true
rm -rf "$HOME/Library/Application Support/AILauncher" "$HOME/Library/Caches/AILauncher"

for L in com.sodaro.sodadesktop.server com.sodaro.sodadesktop.ui; do
  launchctl bootout "$GUI/$L" 2>/dev/null || true
done
sleep 1

write_plist com.sodaro.sodadesktop.server true  "<key>ThrottleInterval</key><integer>5</integer>" \
  /usr/bin/perl "$DEST/launcher.pl"
write_plist com.sodaro.sodadesktop.ui     false "<key>AbandonProcessGroup</key><true/>" \
  /bin/bash "$DEST/open-ui.sh"

launchctl bootstrap "$GUI" "$LA/com.sodaro.sodadesktop.server.plist"
launchctl bootstrap "$GUI" "$LA/com.sodaro.sodadesktop.ui.plist"    # also opens it now

echo "✔ Installed. Soda Desktop is opening full screen and will reopen at every login."
echo "  Dashboard: http://127.0.0.1:$PORT/"
echo "  Logs:      $LOGS"
echo "  Exit full screen: ⌘Q (Chrome/Edge/Brave kiosk) or ⌃⌘F (Safari)."
