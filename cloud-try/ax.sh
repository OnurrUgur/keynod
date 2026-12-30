#!/bin/bash
APP=$1; BIN=$APP/Contents/MacOS/Keynod; T=/tmp/keynod-try; mkdir -p $T out; echo open > $T/lid; echo "charger 80 yes" > $T/power; echo log > $T/lock
swiftc -O -o /tmp/ui cloud-try/ui.swift || exit 1
for v in a c f; do
  echo "=== variant $v"; echo $v > $T/variant
  "$BIN" >> /tmp/app.log 2>&1 & P=$!; sleep 4; open "$APP"; sleep 1; ui() { /tmp/ui $P "$@"; }
  ui press OK > /dev/null; ui press Done > /dev/null
  ui press "Keep Mac Awake*"; sleep 1; echo "-- open"; ui dump | cut -c1-110 | grep -v "Vault\|Store API" | head -40
  ui press Start; sleep 0.5; echo "-- after Start"; ui dump | cut -c1-110 | head -60; sleep 3; echo "-- 3 s later"; ui dump | cut -c1-110 | grep -c .; screencapture -x out/ax-$v.png
  echo "-- by position"; ui hit | cut -c1-110 | head -40
  ui press Stop; sleep 1; echo "-- after Stop"; ui dump | cut -c1-110 | head -50
  kill $P; sleep 1
done
