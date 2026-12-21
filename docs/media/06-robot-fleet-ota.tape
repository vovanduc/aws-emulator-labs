# Render from the repo root:  HOME=/Users/Shared/emudemo vhs docs/media/06-robot-fleet-ota.tape
# Needs a fresh emulator on 9297 and the repo venv (.venv); the tape runs deploy.sh and destroy.sh hidden.
Output docs/media/06-robot-fleet-ota.gif
Output docs/media/06-robot-fleet-ota.mp4

Set Shell bash
Set Width 1400
Set Height 600
Set FontSize 18
Set Padding 24
Set Theme "Catppuccin Mocha"
Set TypingSpeed 10ms
Set Framerate 20

Hide
Type `export HOME=/Users/Shared/emudemo PS1='$ ' PS2='' && source emulator/env.sh 9297 && cd 06-robot-fleet-ota && py() { ../.venv/bin/python "$@"; }`
Enter
Type `./deploy.sh >/dev/null 2>&1 && echo READY-$((1+1))`
Enter
Wait+Screen@120s /READY-2/
Type "clear"
Enter
Show
Sleep 500ms

Type "py fleet_table.py"
Enter
Sleep 3s
Type "py rollout.py walk-v2"
Enter
Sleep 2s
Type `for n in 1 2 3 4 5; do py robot.py duck-0$n; done`
Enter
Sleep 4s
Type "py fleet_table.py"
Enter
Sleep 5s

Type "clear"
Enter
Type "py rollout.py walk-v3"
Enter
Sleep 2s
Type "py robot.py duck-01; py robot.py duck-02"
Enter
Sleep 2s
Type "py robot.py duck-03 --fail; py robot.py duck-04 --fail"
Enter
Sleep 2s
Type "py fleet_table.py"
Enter
Sleep 7s

Hide
Type "./destroy.sh >/dev/null 2>&1; echo GONE-$((1+1))"
Enter
Wait+Screen@120s /GONE-2/
