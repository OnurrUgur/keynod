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
for s in off old old-on sending waiting no-answer never on on-tomorrow on-zone lid battery stale stale-checking stuck unplugged overtaken late not-sent change-refused two; do shot "$s" -tryState $s $us; done
for s in off on-tomorrow; do shot "tr-$s" -tryState $s $tr; done
shot sheet -tryState off -trySheet plain $us; shot sheet-change -tryState on-zone -trySheet plain $us; shot sheet-custom -tryState off -trySheet custom $us
shot sheet-time -tryState on-zone -trySheet time $us; shot sheet-battery -tryState two -trySheet battery $us; shot tr-sheet-battery -tryState off -trySheet battery $tr
xcrun simctl ui "$dev" appearance dark; for s in off lid stuck stale; do shot "dark-$s" -tryState $s $us; done; shot dark-sheet -tryState off -trySheet battery $us
xcrun simctl ui "$dev" appearance light; xcrun simctl ui "$dev" content_size accessibility-large; shot large-lid -tryState lid $us; shot large-sheet -tryState off -trySheet custom $us
ls phone | wc -l
