#!/bin/bash
# The iPhone app's card in every state, in the Simulator. $1: KeynodPhone.app
mkdir -p phone; ID=$(defaults read "$PWD/$1/Info" CFBundleIdentifier)
dev=$(xcrun simctl list devices available | grep -E "iPhone (16|17)" | grep -v "Plus\|Max\|e (" | head -1 | grep -oE "[0-9A-F-]{36}")
xcrun simctl list devices available | grep "$dev"
xcrun simctl bootstatus "$dev" -b > /dev/null; xcrun simctl install "$dev" "$1"
xcrun simctl status_bar "$dev" override --time "20:45" 2>/dev/null
shot() { # name, arguments
  local name=$1; shift
  xcrun simctl launch --terminate-running-process "$dev" "$ID" "$@" > /dev/null || echo "launch failed: $name"
  sleep ${WAIT:-2.5}; xcrun simctl io "$dev" screenshot --type=jpeg "phone/$name.jpg" > /dev/null 2>&1
}
us="-AppleLocale en_US -AppleLanguages (en)"; tr="-AppleLocale en_TR -AppleLanguages (en)"
WAIT=10 shot 00-warm -tryState off $us
for f in ~/Library/Logs/DiagnosticReports/KeynodPhone*; do [ -e "$f" ] && { grep -o '"symbol":"[^"]*"' "$f" | head -30; grep -oE '"(reason|message|type)":"[^"]*"' "$f" | head; xcrun simctl spawn "$dev" log show --last 1m --predicate 'process == "KeynodPhone"' | grep -i 'fatal\|terminat\|exception' | tail -5; exit 1; }; done
for s in ending ended-silent on; do shot "$s" -tryState $s $us; done; shot sheet -tryState ending -trySheet plain $us; xcrun simctl ui "$dev" appearance dark; shot dark-ended -tryState ended-silent $us
ls phone | wc -l
