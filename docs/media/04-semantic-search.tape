# Render from the repo root:  HOME=/Users/Shared/emudemo vhs docs/media/04-semantic-search.tape
# Needs a fresh emulator on 9297 and the lab venv (04-semantic-search/.venv); deploy.sh and destroy.sh run hidden.
Output docs/media/04-semantic-search.gif
Output docs/media/04-semantic-search.mp4

Set Shell bash
Set Width 1200
Set Height 720
Set FontSize 20
Set Padding 24
Set Theme "Catppuccin Mocha"
Set TypingSpeed 20ms
Set Framerate 20

Hide
Type `export HOME=/Users/Shared/emudemo HF_HUB_DISABLE_PROGRESS_BARS=1 && source emulator/env.sh 9297 && cd 04-semantic-search && source .venv/bin/activate && PS1='$ ' PS2=''`
Enter
Type `./deploy.sh >/dev/null 2>&1 && python search.py warmup >/dev/null 2>&1; echo READY-$((1+1))`
Enter
Wait+Screen@180s /READY-2/
Type "clear"
Enter
Show
Sleep 500ms

Type `python search.py "something to keep my drink cold on a hot day"`
Enter
Wait+Screen@30s /3\. /
Sleep 4s

Type "clear"
Enter
Type `python search.py "something to keep my drink cold on a hot day" --category kitchen --max-price 30`
Enter
Wait+Screen@30s /2\. /
Sleep 5s

Hide
Type `./destroy.sh >/dev/null 2>&1; echo GONE-$((1+1))`
Enter
Wait+Screen@60s /GONE-2/
