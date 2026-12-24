# Render from the repo root:
#   DOCKER_CONFIG=$HOME/.docker HOME=/Users/Shared/emudemo vhs docs/media/08-payment-webhook.tape
# Needs a fresh emulator on 9297 with nothing deployed. The batch run waits about two minutes
# for SQS redeliveries; that wait is hidden, so the clip cuts from the command to its output.
Output docs/media/08-payment-webhook.gif
Output docs/media/08-payment-webhook.mp4

Set Shell bash
Set Width 1200
Set Height 900
Set FontSize 18
Set Padding 24
Set Theme "Catppuccin Mocha"
Set TypingSpeed 10ms
Set Framerate 20

Hide
Type `export HOME=/Users/Shared/emudemo PS1='$ ' PS2='' && source emulator/env.sh 9297 && cd 08-payment-webhook`
Enter
Type `./deploy.sh >/dev/null 2>&1 && echo READY-$((1+1))`
Enter
Wait+Screen@120s /READY-2/
Type "clear"
Enter
Show
Sleep 500ms

Type `./scenarios.sh race`
Enter
Wait+Screen@90s /scenarios took/
Sleep 4s
Type "clear"
Enter
Type `./scenarios.sh batch`
Enter
Hide
Wait+Screen@400s /scenarios took/
Show
Sleep 8s

Hide
Type "./destroy.sh >/dev/null 2>&1; echo GONE-$((1+1))"
Enter
Wait+Screen@120s /GONE-2/
