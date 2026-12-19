#!/bin/bash
# Removes Soda Desktop: stops both LaunchAgents, deletes them and the runtime.
GUI="gui/$(id -u)"
for L in com.sodaro.sodadesktop.server com.sodaro.sodadesktop.ui com.sodaro.ailauncher.server com.sodaro.ailauncher.ui; do
  launchctl bootout "$GUI/$L" 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/$L.plist"
done
pkill -f "SodaDesktop/browser-profile" 2>/dev/null || true
pkill -f "AILauncher/browser-profile" 2>/dev/null || true
rm -rf "$HOME/Library/Application Support/SodaDesktop" "$HOME/Library/Caches/SodaDesktop" \
       "$HOME/Library/Application Support/AILauncher" "$HOME/Library/Caches/AILauncher"
echo "✔ Soda Desktop removed. It will no longer open at login."
echo "  (Source files in this folder and logs in ~/Library/Logs/SodaDesktop were kept.)"
