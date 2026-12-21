# Render from the repo root:  HOME=/Users/Shared/emudemo vhs docs/media/01-getting-started.tape
# Needs the emulator running on 9297 (emulator/start.sh 9297).
Output docs/media/01-getting-started.gif
Output docs/media/01-getting-started.mp4

Set Shell bash
Set Width 1200
Set Height 720
Set FontSize 20
Set Padding 24
Set Theme "Catppuccin Mocha"
Set TypingSpeed 30ms
Set Framerate 20

Hide
Type `export HOME=/Users/Shared/emudemo PS1='$ ' PS2='' && clear`
Enter
Show
Sleep 500ms

Type "source emulator/env.sh 9297"
Enter
Sleep 1s
Type "aws sts get-caller-identity"
Enter
Sleep 3s
Type "clear"
Enter
Type "01-getting-started/smoke.sh 9297"
Enter
Wait+Screen@60s /SMOKE OK/
Sleep 4s
