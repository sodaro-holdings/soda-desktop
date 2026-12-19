#!/bin/bash
# Soda Desktop — opens the dashboard full screen once the local service answers.
# Prefers a Chromium browser in kiosk mode (true full screen, its own profile so
# your normal browser windows are untouched). Falls back to Safari full screen.
PORT="${SD_PORT:-8787}"
URL="http://127.0.0.1:$PORT/"
PROFILE="$HOME/Library/Application Support/SodaDesktop/browser-profile"

# Wait up to 90s for the service (it scans apps on start).
for _ in $(seq 1 90); do
  /usr/bin/curl -fsS -o /dev/null --max-time 2 "$URL" && break
  sleep 1
done

for B in "Google Chrome" "Microsoft Edge" "Brave Browser" "Chromium" "Vivaldi"; do
  for D in "/Applications" "$HOME/Applications"; do
    if [ -d "$D/$B.app" ]; then
      mkdir -p "$PROFILE"
      /usr/bin/open -na "$D/$B.app" --args \
        --user-data-dir="$PROFILE" --kiosk --app="$URL" \
        --no-first-run --no-default-browser-check \
        --disable-session-crashed-bubble --noerrdialogs --disable-features=Translate
      echo "$(date '+%F %T') opened in $B (kiosk)"
      exit 0
    fi
  done
done

# Fallback: Safari, then ask macOS to make the window full screen.
/usr/bin/open -a Safari "$URL"
sleep 3
if /usr/bin/osascript <<'OSA'
tell application "Safari" to activate
delay 0.5
tell application "System Events" to tell process "Safari"
  set value of attribute "AXFullScreen" of front window to true
end tell
OSA
then
  echo "$(date '+%F %T') opened in Safari (full screen)"
else
  echo "$(date '+%F %T') opened in Safari — allow Accessibility access for auto full screen, or click the ⛶ button"
fi
