# Render from the repo root:  HOME=/Users/Shared/emudemo vhs docs/media/03-event-driven.tape
# Needs a fresh emulator on 9297 with nothing deployed; the tape runs deploy.sh and destroy.sh hidden.
Output docs/media/03-event-driven.gif
Output docs/media/03-event-driven.mp4

Set Shell bash
Set Width 1200
Set Height 720
Set FontSize 20
Set Padding 24
Set Theme "Catppuccin Mocha"
Set TypingSpeed 10ms
Set Framerate 20

Hide
Type `export HOME=/Users/Shared/emudemo PS1='$ ' PS2='' && source emulator/env.sh 9297`
Enter
Type `03-event-driven/deploy.sh >/dev/null 2>&1 && API=$(aws apigatewayv2 get-apis --query "Items[?Name=='orders-api'].ApiEndpoint | [0]" --output text) && EMAIL=$(aws sqs get-queue-url --queue-name order-email --query QueueUrl --output text) && echo READY-$((1+1))`
Enter
Wait+Screen@120s /READY-2/
Type "clear"
Enter
Show
Sleep 500ms

Type `BODY='{"customer":"an","items":[{"sku":"A1","qty":2,"price":19.99}]}'`
Enter
Type `curl -s --cacert "$AWS_CA_BUNDLE" "$API/orders" -d "$BODY" \`
Enter
Type `  | tee /tmp/o.json | jq -c '{orderId,status,total}'`
Enter
Sleep 1s
Type `ID=$(jq -r .orderId /tmp/o.json)`
Enter
Sleep 1s
Type `curl -s --cacert "$AWS_CA_BUNDLE" "$API/orders/$ID" | jq -c '{status,total}'`
Enter
Sleep 2s
Type `aws sqs receive-message --queue-url "$EMAIL" --max-number-of-messages 10 \`
Enter
Type `  --wait-time-seconds 3 --query 'Messages[].Body' --output text | tr '\t' '\n' | grep "$ID"`
Enter
Sleep 4s

Type "clear"
Enter
Type `BODY='{"customer":"binh","items":[{"sku":"TV","qty":2,"price":750.5}]}'`
Enter
Type `curl -s --cacert "$AWS_CA_BUNDLE" "$API/orders" -d "$BODY" \`
Enter
Type `  | tee /tmp/o.json | jq -c '{orderId,status,total}'`
Enter
Sleep 1s
Type `ID=$(jq -r .orderId /tmp/o.json)`
Enter
Sleep 1s
Type `curl -s --cacert "$AWS_CA_BUNDLE" "$API/orders/$ID" | jq -c '{status,total}'`
Enter
Sleep 2s
Type `aws sqs receive-message --queue-url "$EMAIL" --max-number-of-messages 10 \`
Enter
Type `  --wait-time-seconds 3 --query 'Messages[].Body' --output text | tr '\t' '\n' | grep "$ID"`
Enter
Sleep 5s

Hide
Type "03-event-driven/destroy.sh >/dev/null 2>&1; rm -f /tmp/o.json; echo GONE-$((1+1))"
Enter
Wait+Screen@120s /GONE-2/
