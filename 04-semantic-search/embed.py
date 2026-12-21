"""Local text embeddings: BGE small (384 dimensions, int8 ONNX, about 65 MB) on the CPU.

The model revision is pinned, so every machine gets the same weights.
"""
from pathlib import Path

from fastembed import TextEmbedding
from huggingface_hub import snapshot_download

MODEL = "BAAI/bge-small-en-v1.5"
REPO, REVISION = "Qdrant/bge-small-en-v1.5-onnx-Q", "aa8f8b060edb00e03bfdd08813a2949946c8ba55"
DIM = 384


def load():
    path = snapshot_download(REPO, revision=REVISION, cache_dir=Path(__file__).parent / ".cache")
    return TextEmbedding(MODEL, specific_model_path=path, providers=["CPUExecutionProvider"])


def embed_docs(model, texts):
    return [v.tolist() for v in model.embed(texts)]


def embed_query(model, text):
    return next(iter(model.query_embed(text))).tolist()
