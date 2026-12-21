# Render from the repo root:  HOME=/Users/Shared/emudemo vhs docs/media/04-bedrock-stub.tape
# Needs an emulator on 9297 and the lab venv (04-semantic-search/.venv). Same InvokeModel call as 04-semantic-search/bedrock_probe.py.
Output docs/media/04-bedrock-stub.gif
Output docs/media/04-bedrock-stub.mp4

Set Shell bash
Set Width 1200
Set Height 720
Set FontSize 20
Set Padding 24
Set Theme "Catppuccin Mocha"
Set TypingSpeed 12ms
Set Framerate 20

Hide
Type `export HOME=/Users/Shared/emudemo && source emulator/env.sh 9297 && source 04-semantic-search/.venv/bin/activate && PS1='$ ' PS2='' && clear`
Enter
Show
Sleep 500ms

Type `python - <<'PY'`
Enter
Type `import boto3, json`
Enter
Type `from botocore.exceptions import ClientError`
Enter
Type `br = boto3.client("bedrock-runtime")`
Enter
Type `body = json.dumps({"inputText": "waterproof hiking boots"})`
Enter
Type `try:`
Enter
Type `    br.invoke_model(modelId="amazon.titan-embed-text-v2:0", body=body)`
Enter
Type `except ClientError as e:`
Enter
Type `    print("HTTP", e.response["ResponseMetadata"]["HTTPStatusCode"], e.response["Error"]["Code"])`
Enter
Type `    print(e.response["Error"]["Message"])`
Enter
Type `PY`
Enter
Wait+Screen@30s /No model runs/
Sleep 5s
