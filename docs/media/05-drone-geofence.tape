# Render from the repo root:  HOME=/Users/Shared/emudemo vhs docs/media/05-drone-geofence.tape
# Needs a fresh emulator on 9297 with nothing deployed; the tape runs deploy.sh and destroy.sh hidden.
Output docs/media/05-drone-geofence.gif
Output docs/media/05-drone-geofence.mp4

Set Shell bash
Set Width 1200
Set Height 720
Set FontSize 20
Set Padding 24
Set Theme "Catppuccin Mocha"
Set TypingSpeed 10ms
Set Framerate 20

Hide
Type `export HOME=/Users/Shared/emudemo PS1='$ ' PS2='' && source emulator/env.sh 9297 && cd 05-drone-geofence`
Enter
Type `./deploy.sh >/dev/null 2>&1 && echo READY-$((1+1))`
Enter
Wait+Screen@120s /READY-2/
Type "clear"
Enter
Show
Sleep 500ms

Type `./demo.sh drone-01`
Enter
Wait+Screen@120s /first altitude alert/
Sleep 6s

Hide
Type "./destroy.sh >/dev/null 2>&1; echo GONE-$((1+1))"
Enter
Wait+Screen@120s /GONE-2/
