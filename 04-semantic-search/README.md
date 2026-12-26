# 04 · Semantic product search

Search a product catalog by meaning: "shoes for muddy forest paths" finds hiking boots, although neither word appears in the product text. The embedding model runs on your CPU, the vectors live in [Amazon S3 Vectors](https://docs.aws.amazon.com/AmazonS3/latest/userguide/s3-vectors.html), and the search sits behind an HTTP API and a Lambda, like the Orders API in labs 02 and 03. All of it runs on [AWS Emulator](https://docs.aws.amazon.com/emulator/latest/userguide/what-is-service.html), with no AWS account.

```mermaid
flowchart LR
  subgraph your machine
    M[BGE small<br/>local CPU model]
    C[catalog.json<br/>40 products]
    Q[search.py]
  end
  subgraph emulator
    V[(S3 Vectors<br/>index products)]
    G[HTTP API<br/>POST /search] --> L[Lambda search-api]
  end
  C -->|ingest.py: embed| M
  M -->|put-vectors + metadata| V
  Q -->|embed the query| M
  Q -->|vector + filter| G
  L -->|query-vectors topK + filter| V
```

## Run it

You need Docker, the AWS CLI v2, `zip` and Python 3.12 or 3.13 (I ran the lab on 3.13 and CI uses 3.12; the repo's default Python here is newer and I did not try the model runtime on it). From the repo root:

```bash
emulator/start.sh 9297                 # terminal 1: the emulator (stays in the foreground)

source emulator/env.sh 9297            # terminal 2: point the CLI and SDKs at it
cd 04-semantic-search
python3.13 -m venv .venv && .venv/bin/pip install -r requirements.txt
./deploy.sh                            # 5 steps; the first run downloads the 65 MB model
.venv/bin/python search.py "shoes for muddy forest paths"
.venv/bin/python search.py "shoes for muddy forest paths" --category shoes --max-price 100
.venv/bin/pytest -q
.venv/bin/python bench.py              # latency of each step
./destroy.sh
```

The emulator keeps state in memory only: stopping it removes the vectors too, so `deploy.sh` always embeds the catalog again (about a quarter of a second once the model is cached).

## Why the client embeds the query

On AWS you would call Bedrock from the Lambda: `InvokeModel` with `amazon.titan-embed-text-v2:0` for the query, then `QueryVectors`. That path does not work on the emulator, for two separate reasons:

- Bedrock Runtime runs no model. `InvokeModel` on an embeddings model returns HTTP 424 `ModelErrorException: No model runs in this Amazon Bedrock Runtime emulator, so it serves no embedding inference for amazon.titan-embed-text-v2:0`. Same for `cohere.embed-english-v3`. `Converse` answers, but with a fixed sentence that says no language model ran (`bedrock_probe.py` shows all of it).
- The emulator's Lambda runtime has its own boto3 (version `1.0.0`, in `/var/runtime`). I did not try to ship a model and `onnxruntime` in the function zip, so whether that works is open. The lab's virtual environment with them is 200 MB, too much for a function package in a lab that should stay small.

So the lab splits the work. `ingest.py` and `search.py` run on your machine, embed with a real local model (BGE small), and everything that is an AWS API call goes to the emulator. The Lambda gets a ready query vector, builds the metadata filter and calls `QueryVectors`. To move this to AWS, replace `embed.embed_query` with a Bedrock call and make the Lambda do the embedding. The index must be rebuilt with the same model, and Titan's dimension (256, 512 or 1024) replaces 384.

## What it measured

On a MacBook (Apple silicon, CPU only), emulator v1.0.1344, 40 products:

| Step | Result |
|---|---|
| Model | `BAAI/bge-small-en-v1.5`, int8 ONNX, 384 dimensions, 65 MB on disk (revision pinned in `embed.py`) |
| First run | 4.1 s to download and load the model, then it is cached |
| Embed the catalog | 40 texts in 104 ms (2.6 ms each) |
| `put-vectors` | 40 vectors in one call, 91 ms |
| Embed one query | median 2.3 ms |
| `QueryVectors` direct | median 2.7 ms, p95 4.5 ms; with a category and price filter median 4.7 ms |
| `POST /search` (embed, HTTP API, Lambda, `QueryVectors`) | median 12.6 ms, p95 17.7 ms; the first call after deploy took about 150 ms, and this measurement does not isolate a Lambda cold start from other first-call costs |

These are emulator numbers on 40 vectors. They say nothing about S3 Vectors latency on AWS.

## Quality, honestly

The three test queries were written before the first run. No expected product's name shares a word with its query, and each lands in the top 3. The descriptions are not that clean: the boots description contains "for" (the query has "for" too), the bottle description contains "hot", and only the headphones share nothing with their query.

| Query | Top 3 |
|---|---|
| shoes for muddy forest paths | Trail running shoes, **Waterproof hiking boots**, Rubber rain boots |
| something to keep my drink cold on a hot day | **Insulated steel bottle**, Ultrasonic humidifier, Gooseneck kettle |
| a quiet way to listen to music on a long flight | **Noise cancelling headphones**, Portable Bluetooth speaker, USB studio microphone |

Rank 1 is the expected product for two of the three queries, and for the first one the boots are second behind another pair of trail shoes. After the first hit the results get weak: a humidifier and a kettle for "keep my drink cold". A small model on a 40-item catalog finds the right neighbourhood, not a perfect order. The same ranking came out on an x86_64 container (Python 3.12) and on the Mac, which is why the lab can run in CI.

## Real Titan embeddings (optional)

`bedrock_compare.py` embeds the same catalog and 8 queries with real Amazon Titan Text Embeddings V2 and compares the ranking with BGE. Only the text to embed goes to AWS. Both sets of vectors stay in S3 Vectors on the emulator: BGE in the index `products` (384 dimensions), Titan in `products-titan` (1024). The Lambda and the HTTP API are not used here.

You need the lab deployed and credentials for an AWS account that allows `bedrock:InvokeModel` on `amazon.titan-embed-text-v2:0` in `us-east-1`. One run makes 48 `InvokeModel` calls (953 input tokens), which a personal account pays for. `env.sh` drops the `AWS_*` keys so that nothing meant for the emulator reaches a real account, so copy them to `SANDBOX_*` names first:

```bash
# paste the temporary credentials (export AWS_ACCESS_KEY_ID=... and so on), then:
export SANDBOX_AWS_ACCESS_KEY_ID="$AWS_ACCESS_KEY_ID"
export SANDBOX_AWS_SECRET_ACCESS_KEY="$AWS_SECRET_ACCESS_KEY"
export SANDBOX_AWS_SESSION_TOKEN="$AWS_SESSION_TOKEN"
source ../emulator/env.sh 9297
.venv/bin/python bedrock_compare.py
```

Measured on 2026-12-25 with emulator v1.0.1344 and this lab at commit `f8b2ef4`. The expected products were written before the first run.

| | BGE small (local CPU) | Titan V2 (Bedrock, `us-east-1`) |
|---|---|---|
| Expected product in the top 3 | 8 of 8 | 8 of 8 |
| Expected product ranked first | 6 of 8 | 7 of 8 |
| Embed one query, median (min to max) | 16 ms (4 to 23) | 362 ms (357 to 388) |

The Titan times are round trips from a machine in Vietnam, network included, so they are not the speed of the model. Eight queries on 40 products illustrate the difference between two rankings. They do not rank the models. Cosine distances from two models are not comparable either, only the order is.

## Emulator behavior I checked against the AWS docs

`probe_edges.py` makes the calls below on a scratch bucket.

- **IAM is evaluated for S3 Vectors.** A Lambda whose role has only `s3vectors:QueryVectors` fails with `AccessDeniedException ... not authorized to perform: s3vectors:GetVectors`. The handler always sets `returnMetadata=True`, so this happens for an unfiltered query too, not only for a filtered one. The AWS docs say that filters and `returnMetadata` need `GetVectors` next to `QueryVectors`; the emulator follows that rule, and `test_filtered_query_needs_get_vectors_permission` pins it. API Gateway then answers 500, and the emulator log has `this route's function ended in an unhandled error`. A query with no filter and no metadata under `QueryVectors` alone is not covered, because the handler never sends one.
- **New buckets create `ENHANCED` indexes**, which the docs describe for buckets created on or after 30 September 2026. `get-index` returns `"indexMode": "ENHANCED"`.
- **Limits match the docs where I looked:** 501 vectors in one `PutVectors` is rejected (`Member must have length between 1 and 500`), dimension 5000 is rejected (`between 1 and 4096`), and `$startsWith`, `$in` and `$and` filters work.
- **Filter errors carry no detail.** A filter on a non-filterable key, or with an unknown operator, returns only `ValidationException: Invalid filter`. I did not compare the text with AWS.
- **`topK=1000` is accepted** and returns every vector; the AWS limits page allows up to 10,000. My Lambda caps `topK` at 30 on its own. I did not try 10,001.
- **A key written twice is overwritten**, metadata included.
- **Bedrock Runtime:** see above. The control plane still lists 126 foundation models, 13 of them embedding models, so `list-foundation-models` tells you nothing about what `InvokeModel` can do.

## Files

| File | What it does |
|---|---|
| `deploy.sh`, `destroy.sh` | Create and delete the vector bucket, index, IAM role, Lambda and HTTP API; `deploy.sh` ends with `ingest.py` |
| `catalog.json` | 40 products in 8 categories with a price |
| `embed.py` | The local model (BGE small, pinned revision) |
| `ingest.py` | Embed the catalog, `put-vectors` with `category`, `price`, `name` and `description` as metadata |
| `src/handler.py` | The Lambda: validate the request, build the filter, `query-vectors` |
| `search.py` | Embed a query and call the API |
| `tests/test_search.py` | Top 3 for three queries, category and price filters, empty result, bad input, the `GetVectors` rule |
| `bench.py`, `bedrock_probe.py`, `probe_edges.py` | Latency, the Bedrock answers, the S3 Vectors edge cases |
| `bedrock_compare.py` | Optional: BGE against real Titan V2 embeddings, needs AWS credentials |
