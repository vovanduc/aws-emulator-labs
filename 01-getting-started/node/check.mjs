// Calls STS and S3 through the AWS SDK for JavaScript v3. Endpoint, credentials and region come from env.sh.
import { STSClient, GetCallerIdentityCommand } from "@aws-sdk/client-sts";
import { S3Client, CreateBucketCommand, DeleteBucketCommand } from "@aws-sdk/client-s3";

for (const [name, run] of [
  ["sts get-caller-identity", async () => (await new STSClient({}).send(new GetCallerIdentityCommand({}))).Account],
  ["s3 create+delete bucket", async () => {
    const s3 = new S3Client({});
    const Bucket = `node-check-${Date.now()}`;
    await s3.send(new CreateBucketCommand({ Bucket }));
    await s3.send(new DeleteBucketCommand({ Bucket }));
    return Bucket;
  }],
]) {
  try {
    console.log(name, "->", await run());
  } catch (e) {
    console.log(name, "-> FAILED:", e.name, "|", e.message, "|", e.cause?.code ?? "");
  }
}
