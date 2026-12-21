# Render from the repo root:  HOME=/Users/Shared/emudemo vhs docs/media/02-orders-api.tape
# Needs a fresh emulator on 9297 (emulator/start.sh 9297); the tape runs destroy.sh at the end.
Output docs/media/02-orders-api.gif
Output docs/media/02-orders-api.mp4

Set Shell bash
Set Width 1200
Set Height 720
Set FontSize 20
Set Padding 24
Set Theme "Catppuccin Mocha"
Set TypingSpeed 15ms
Set Framerate 20

Hide
Type `export HOME=/Users/Shared/emudemo PS1='$ ' PS2='' && source emulator/env.sh 9297 && clear`
Enter
Show
Sleep 500ms

Type "02-serverless-api/deploy.sh"
Enter
Wait+Screen@90s /127.0.0.1:/
Sleep 1s
Type `API=$(cat 02-serverless-api/.api-url)`
Enter
Sleep 500ms
Type `BODY='{"customer":"an","items":[{"sku":"A1","qty":2,"price":9.5}]}'`
Enter
Sleep 500ms
Type "clear"
Enter
Type `curl -s --cacert "$AWS_CA_BUNDLE" "$API/orders" \`
Enter
Type `  -H 'content-type: application/json' -d "$BODY" \`
Enter
Type `  -o /tmp/order.json -w 'HTTP %{http_code}\n'; jq . /tmp/order.json`
Enter
Sleep 3s
Type `ID=$(jq -r .orderId /tmp/order.json)`
Enter
Sleep 500ms
Type "clear"
Enter
Type `curl -s --cacert "$AWS_CA_BUNDLE" "$API/orders/$ID" | jq .`
Enter
Sleep 3s
Type "clear"
Enter
Type ".venv/bin/pytest 02-serverless-api/tests -q"
Enter
Wait+Screen@60s /10 passed/
Sleep 3s

Hide
Type "02-serverless-api/destroy.sh; rm -f /tmp/order.json"
Enter
Wait+Screen@60s /destroyed/
