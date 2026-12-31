
# --- What changed on the last day, and two things at once. Sourced by live.sh.
again() { pkill -9 -x Keynod; sleep 1; rm -f $T/heat $T/hang $T/answers $T/told $T/slept $T/phone; echo open > $T/lid; echo "charger 80 yes" > $T/power; echo log > $T/lock; root "pmset -a disablesleep 0"; run; }
phone() { rm -f $T/answers; echo "$1" > $T/phone; }
answer() { cat $T/answers 2>/dev/null; }
told() { tail -1 $T/told 2>/dev/null; }
quiet() { ok "$1" "! off && ! held && [ \"$(told)\" = off ]"; }

say "Heat, one step before critical, on battery with the lid closed"
again; echo "battery 80 no" > $T/power; phone "15 yes"; soon "started from the iPhone" "off && [ \"\$(answer)\" = done ]" 60
echo closed > $T/lid; echo serious > $T/heat; sleep 13; ok "it goes on" "off && held"; echo "  told: $(told)"
echo critical > $T/heat; soon "critical ends it" "! off" 80; soon "and the Mac is put to sleep" "[ -s $T/slept ]" 40; soon "nothing is held, the iPhone hears it" "! held && [ \"\$(told)\" = off ]" 40
say "Critical heat, closed, with a display on a charger"
again; phone "15 no"; soon "started" "off && [ \"\$(answer)\" = done ]" 60; echo closed-display > $T/lid; sleep 2; ok "no sleep yet" "[ ! -s $T/slept ]"
echo critical > $T/heat; soon "it ends" "! off" 80; soon "and the Mac is put to sleep" "[ -s $T/slept ]" 40
say "Without the heat a closed Mac with a display stays on when it ends"
again; phone "15 no"; soon "started" off 60; echo closed-display > $T/lid; echo "battery 80 no" > $T/power; soon "unplugging ends it" "! off" 80; sleep 6; ok "not put to sleep" "[ ! -s $T/slept ]"
say "The helper says nothing: the iPhone hears that it failed, and nothing starts later"
again; echo yes > $T/hang; phone "15 no"; soon "the answer is failed" "[ \"\$(answer)\" = failed ]" 260; ok "the iPhone never heard of a session" "! grep -q awake $T/told"; ok "nothing is held" "! held"
rm $T/hang; sleep 6; ok "the helper's late answer starts nothing" "! off && ! held && ! grep -q awake $T/told"; soon "no helper is left" "! pgrep -f awake-guard" 60
phone "15 no"; soon "the next start works" "off && [ \"\$(answer)\" = done ]" 80
say "A helper that never comes back"
again; echo yes > $T/hang; phone "15 no"; soon "the answer is failed" "[ \"\$(answer)\" = failed ]" 260; rm -f $T/told; soon "it is replaced" "! pgrep -f awake-guard" 440; rm $T/hang; sleep 3; ok "sleep is on, nothing is held" "! off && ! held"; echo "  told since: $(tr '\n' ' ' < $T/told 2>/dev/null)"
say "Someone at the Mac takes over a start that hangs"
again; echo yes > $T/hang; phone "15 no"; sleep 3; panel; ui dump | cut -c1-90 | sed -n 2,12p; ui press Stop; rm $T/hang; soon "stopped" "! off && ! held" 60; sleep 46; ok "and it stays stopped" "! off && ! held"; echo "  answer: $(answer)"
say "Sleep is stuck off: the lid still locks"
again; phone "15 yes"; soon "started" off 60; root "cp /etc/sudoers.d/keynod-pmset /tmp/rule; rm /etc/sudoers.d/keynod-pmset"; panel; ui press Stop; sleep 3; ok "sleep is still off" off; panel; ui text "This Mac still"; shot live-09-stuck; rm -f $T/locks; echo "  told: $(told)"
echo closed > $T/lid; soon "closing the lid locks" "[ -s $T/locks ]" 60; root "cp /tmp/rule /etc/sudoers.d/keynod-pmset; chmod 440 /etc/sudoers.d/keynod-pmset"; soon "with the rule back, sleep is on" "! off" 80; echo open > $T/lid
say "Everything at once"
again; phone "15 no"; soon "started" off 60; echo closed > $T/lid; echo critical > $T/heat; echo "battery 10 no" > $T/power; phone "30 yes"; pkill -9 -f awake-guard
soon "sleep is back on" "! off" 120; sleep 5; ok "and stays on" "! off && ! held"; ok "the Mac was put to sleep" "[ -s $T/slept ]"; echo "  answer: $(answer), told: $(told)"
again; phone "15 no"; soon "started" off 60
for i in 1 2 3 4 5 6; do echo "battery 80 no" > $T/power; sleep 0.3; echo "charger 80 yes" > $T/power; sleep 0.7; done; ok "a plug that wobbles doesn't leave it half on" "{ off && held; } || { ! off && ! held; }"; echo "  told: $(told)"
panel; ui press Stop; phone "15 no"; sleep 8; echo "  Stop and a start at once: answer $(answer), told $(told)"; ok "both halves agree" "{ off && held; } || { ! off && ! held; }"
say "Both processes killed, then started again"
again; phone "15 no"; soon "started" off 60; pkill -9 -x Keynod; sleep 3; echo "  sleep off after that: $(off && echo yes || echo no)"; run; soon "sleep is back on" "! off" 80; ok "nothing goes on" "! held"
say "The time is up while the lid is closed"
again; phone "1.2 no"; soon "started" off 60; echo closed > $T/lid; soon "it ends" "! off" 330; soon "the Mac is put to sleep" "[ -s $T/slept ]" 40; echo "  told: $(tr '\n' ' ' < $T/told)"
