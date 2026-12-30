#!/bin/bash
swiftc -O -o /tmp/ui cloud-try/ui.swift && swiftc -o /tmp/mini cloud-try/mini.swift || exit 1
mini() { /tmp/mini & M=$!; sleep 3; [ "$1" = enhanced ] && /tmp/ui $M enhance
  for n in A B C D E F; do echo "=== $1 $n"; /tmp/ui $M press "Moon $n"; /tmp/ui $M press "Start $n"; sleep 0.5; /tmp/ui $M dump | grep -E "panel $n|left $n|Start $n|Stop $n|Moon $n"; [ $n = A ] && { screencapture -x out/mini-$1.png; echo "-- by position"; /tmp/ui $M hit | grep " $n"; }; /tmp/ui $M press "Stop $n"; /tmp/ui $M press "Moon $n" > /dev/null; sleep 0.5; done; kill $M; }
mkdir -p out; mini plain; mini enhanced
