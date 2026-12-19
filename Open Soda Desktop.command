#!/bin/bash
# Reopens the Soda Desktop dashboard full screen (e.g. after you ⌘Q'd it).
DEST="$HOME/Library/Application Support/SodaDesktop"
if [ ! -f "$DEST/open-ui.sh" ]; then
  echo "Soda Desktop isn't installed yet — double-click 'Install Soda Desktop.command' first."; exit 1
fi
launchctl kickstart "gui/$(id -u)/com.sodaro.sodadesktop.server" 2>/dev/null || true
/bin/bash "$DEST/open-ui.sh"
