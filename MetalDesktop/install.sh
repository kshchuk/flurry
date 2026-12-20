#!/bin/zsh
# Build FlurryDesktop and run it as a live desktop background at every login.
#   ./install.sh            build, install, start
#   ./install.sh --build    only build ./FlurryDesktop here
#   ./install.sh --remove   stop and remove
# Extra options for the app go after "--", e.g.  ./install.sh -- -fps 24 -preset fire
set -e
cd "$(dirname "$0")"

LABEL="local.flurry-desktop"
DEST="$HOME/Library/Application Support/FlurryDesktop"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

if [[ "$1" == "--remove" ]]; then
  launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
  rm -f "$AGENT"
  rm -rf "$DEST"
  echo "FlurryDesktop removed."
  exit 0
fi

swiftc -O FlurryDesktop.swift -o FlurryDesktop
echo "Built ./FlurryDesktop"
[[ "$1" == "--build" ]] && exit 0

args=()
if [[ "$1" == "--" ]]; then shift; args=("$@"); fi

mkdir -p "$DEST" "$HOME/Library/LaunchAgents"
cp FlurryDesktop "$DEST/FlurryDesktop"

{
  print '<?xml version="1.0" encoding="UTF-8"?>'
  print '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
  print '<plist version="1.0">'
  print '<dict>'
  print "  <key>Label</key><string>$LABEL</string>"
  print '  <key>ProgramArguments</key><array>'
  print "    <string>$DEST/FlurryDesktop</string>"
  for a in "${args[@]}"; do print "    <string>$a</string>"; done
  print '  </array>'
  print '  <key>RunAtLoad</key><true/>'
  print '  <key>KeepAlive</key><true/>'
  print '  <key>ProcessType</key><string>Interactive</string>'
  print '</dict>'
  print '</plist>'
} > "$AGENT"

launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
launchctl bootstrap "$DOMAIN" "$AGENT"
echo "FlurryDesktop installed and running ($AGENT)."
echo "Tip: set a plain black desktop picture so no other animated wallpaper runs underneath."
