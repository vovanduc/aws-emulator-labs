# Render from the repo root:  HOME=/Users/Shared/emudemo vhs docs/media/03-break-and-fix.tape
# Needs an emulator on 9297. The same case as 03-event-driven/break-and-fix.sh, CASE 1; setup and cleanup are hidden.
Output docs/media/03-break-and-fix.gif
Output docs/media/03-break-and-fix.mp4

Set Shell bash
Set Width 1200
Set Height 720
Set FontSize 20
Set Padding 24
Set Theme "Catppuccin Mocha"
Set TypingSpeed 12ms
Set Framerate 20

Hide
Type `export HOME=/Users/Shared/emudemo PS1='$ ' PS2='' && source emulator/env.sh 9297`
Enter
Type `TOPIC=$(aws sns create-topic --name bf-topic --query TopicArn --output text) && QURL=$(aws sqs create-queue --queue-name bf-queue --query QueueUrl --output text) && QARN=$(aws sqs get-queue-attributes --queue-url "$QURL" --attribute-names QueueArn --query Attributes.QueueArn --output text) && aws sns subscribe --topic-arn "$TOPIC" --protocol sqs --notification-endpoint "$QARN" --attributes RawMessageDelivery=true >/dev/null && POLICY=$(jq -nc --arg q "$QARN" --arg src "$TOPIC" '{Policy:({Version:"2012-10-17",Statement:[{Effect:"Allow",Principal:{Service:"sns.amazonaws.com"},Action:"sqs:SendMessage",Resource:$q,Condition:{ArnEquals:{"aws:SourceArn":$src}}}]}|tojson)}') && echo READY-$((1+1))`
Enter
Wait+Screen@60s /READY-2/
Type "clear"
Enter
Show
Sleep 500ms

Type `aws sns publish --topic-arn "$TOPIC" --message before-fix --query MessageId --output text`
Enter
Sleep 2s
Type `aws sqs receive-message --queue-url "$QURL" --wait-time-seconds 3 \`
Enter
Type `  --query 'Messages[].Body' --output json | jq -c .`
Enter
Wait+Screen@20s /null/
Sleep 3s

Type "clear"
Enter
Type `jq -r .Policy <<<"$POLICY" | jq -c .`
Enter
Sleep 4s
Type `aws sqs set-queue-attributes --queue-url "$QURL" --attributes "$POLICY"`
Enter
Sleep 1s
Type `aws sns publish --topic-arn "$TOPIC" --message after-fix --query MessageId --output text`
Enter
Sleep 2s
Type `aws sqs receive-message --queue-url "$QURL" --wait-time-seconds 3 \`
Enter
Type `  --query 'Messages[].Body' --output json | jq -c .`
Enter
Wait+Screen@20s /after-fix"\]/
Sleep 4s

Hide
Type `aws sns delete-topic --topic-arn "$TOPIC"; aws sqs delete-queue --queue-url "$QURL"; echo GONE-$((1+1))`
Enter
Wait+Screen@60s /GONE-2/
