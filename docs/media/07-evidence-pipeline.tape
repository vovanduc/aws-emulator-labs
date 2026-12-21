# Render from the repo root:  HOME=/Users/Shared/emudemo vhs docs/media/07-evidence-pipeline.tape
# Needs a fresh emulator on 9297 with nothing deployed; the tape runs deploy.sh and destroy.sh hidden
# (destroy.sh waits for the 60 s clip lock to end, so the last hidden step takes about a minute).
Output docs/media/07-evidence-pipeline.gif
Output docs/media/07-evidence-pipeline.mp4

Set Shell bash
Set Width 1200
Set Height 720
Set FontSize 20
Set Padding 24
Set Theme "Catppuccin Mocha"
Set TypingSpeed 10ms
Set Framerate 20

Hide
Type `export HOME=/Users/Shared/emudemo PS1='$ ' PS2='' && source emulator/env.sh 9297 && cd 07-evidence-pipeline`
Enter
Type `./deploy.sh >/dev/null 2>&1 && echo READY-$((1+1))`
Enter
Wait+Screen@120s /READY-2/
Type "clear"
Enter
Show
Sleep 500ms

Type `../.venv/bin/python camera_sim.py idle-hour`
Enter
Wait+Screen@60s /sent /
Sleep 4s
Type `./show-events.sh`
Enter
Sleep 2s
Type `ID=$(./show-events.sh | jq -r .event_id)`
Enter
Sleep 3s
Type `../.venv/bin/python review.py $ID approve`
Enter
Sleep 4s
Type `./show-events.sh`
Enter
Sleep 3s
Type `./delete-evidence.sh $ID`
Enter
Sleep 6s

Hide
Type "./destroy.sh >/dev/null 2>&1; echo GONE-$((1+1))"
Enter
Wait+Screen@240s /GONE-2/
