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
for s in off old old-on sending waiting no-answer never on on-tomorrow on-zone lid battery stale stale-checking stuck ending ended-silent unplugged overtaken late not-sent change-refused two; do shot "$s" -tryState $s $us; done
for f in plain custom time battery; do shot "sheet-$f" -tryState off -trySheet $f $us; done; shot sheet-change -tryState on -trySheet plain $us; shot tr-on -tryState on $tr; shot tr-sheet -tryState off -trySheet time $tr
xcrun simctl ui "$dev" appearance dark; for s in on ended-silent stuck; do shot "dark-$s" -tryState $s $us; done; xcrun simctl ui "$dev" content_size accessibility-extra-large; for s in on ending ended-silent unplugged; do shot "big-$s" -tryState $s $us; done
ls phone | wc -l
