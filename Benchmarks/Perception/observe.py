"""Blind two-alternative forced choice. This process never opens the answer key."""
from pathlib import Path
import json
import argparse
import hashlib

# Freeze the concepts and models across all five subjects. Score only image pixels.
PROMPTS = (
    "a real photograph taken with a camera.",
    "a computer-generated 3d rendering.",
    "a photograph of a real scene.",
    "a computer graphics image of a virtual scene.",
    "a photo of the natural environment.",
    "a digitally rendered 3d environment.",
)
MODELS = {
    "clip": ("openai/clip-vit-base-patch32", "3d74acf9a28c67741b2f4f2ea7635f0aaf6f0268", "pytorch_model.bin",
             "a63082132ba4f97a80bea76823f544493bffa8082296d62d71581a4feff1576f"),
    "siglip": ("google/siglip-base-patch16-224", "7fd15f0689c79d79e38b1c2e2e2370a7bf2761ed", "model.safetensors",
               "2c63cb7d1f2e95ba501893cbb8faeb4ea9a3af295498d35097126228659c2af8"),
}

def assess(name, models, deck, download):
    from transformers import AutoModel, AutoProcessor
    import torch
    from PIL import Image
    model_id, revision, weights, digest = MODELS[name]
    directory = models / name
    if download:
        from huggingface_hub import snapshot_download
        snapshot_download(model_id, revision=revision, local_dir=directory,
                          allow_patterns=["*.json", "merges.txt", "spiece.model", weights])
    with (directory / weights).open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != digest:
            raise ValueError("Unexpected model weights")
    processor = AutoProcessor.from_pretrained(directory, use_fast=False, local_files_only=True)
    model = AutoModel.from_pretrained(directory, local_files_only=True, weights_only=True).eval()
    torch.set_num_threads(6)
    pairs = json.loads((deck / "pairs.json").read_text())
    results = []
    with torch.inference_mode():
        for pair in pairs:
            images = [Image.open(deck / pair[side]).convert("RGB") for side in ("a", "b")]
            assert all(img.size == (960, 540) for img in images)
            inputs = processor(text=PROMPTS, images=images, return_tensors="pt", padding="max_length")
            scores = model(**inputs).logits_per_image
            preference = (scores[:, ::2] - scores[:, 1::2]).mean(1).tolist()
            gap = preference[0] - preference[1]
            if gap == 0:
                raise ValueError("A tie requires a declared tie policy")
            results.append(dict(id=pair["id"], answer="a" if gap > 0 else "b", gap=gap))
    return dict(observer=model_id, revision=revision, trials=results)

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("deck", type=Path)
    parser.add_argument("models", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--download", action="store_true")
    args = parser.parse_args()
    args.destination.mkdir(exist_ok=True, parents=True)
    for name in MODELS:
        result = assess(name, args.models, args.deck, args.download)
        (args.destination / (name + ".json")).write_text(json.dumps(result, indent=2) + "\n")
        print(name, len(result["trials"]), "responses locked", flush=True)

if __name__ == "__main__":
    main()
