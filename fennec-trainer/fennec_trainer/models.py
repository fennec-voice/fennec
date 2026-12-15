"""The fine-tuning bases: Hugging Face speech models, and how to run them.

Each base is downloaded by `fennec-train` into the Modal volume's
models/hf/<base>/ (with the revision in REVISION); its adapters live in
finetunes/<base>/<name>/.
"""

from __future__ import annotations

import os
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import numpy as np

# FENNEC_TRAINER_HOME, default ~/fennec-trainer; the Modal container points it at the volume's models/
MODELS_DIR = Path(os.environ.get("FENNEC_TRAINER_HOME") or Path.home() / "fennec-trainer").expanduser()


def now_iso() -> str:
    return datetime.now(UTC).isoformat(timespec="seconds")


def base_dir(base: str) -> Path:
    return MODELS_DIR / "hf" / base


def adapter_dir(base: str, name: str) -> Path:
    return MODELS_DIR / "finetunes" / base / name


def package_dir(base: str, name: str) -> Path:
    return MODELS_DIR / "fennec" / f"{base}-{name}.fennecmodel"


# The languages Whisper hears (its tokenizer's list), as ISO 639-1 codes and
# Whisper's own for Javanese (jw), Hawaiian (haw) and Cantonese (yue).
WHISPER_LANGUAGES = (
    "en zh de es ru ko fr ja pt tr pl ca nl ar sv it id hi fi vi he uk el ms cs ro da hu ta no th ur hr bg lt la mi ml "
    "cy sk te fa lv bn sr az sl kn et mk br eu is hy ne mn bs kk sq sw gl mr pa si km sn yo so af oc ka be tg sd gu am "
    "yi lo uz fo ht ps tk nn mt sa lb my bo tl mg as tt haw ln ha ba jw su yue").split()
# The codes some catalogs use for a language Whisper names otherwise: a model is trained in the speaker's
# code, and Whisper is asked in its own.
WHISPER_CODES = {"nb": "no", "jv": "jw"}
WHISPER_LANGUAGES += list(WHISPER_CODES)
# Written without spaces between words, so word error rate can't score them
# (the app's Language.unspaced, and Cantonese).
UNSPACED = {"ja", "zh", "th", "lo", "km", "my", "bo", "yue"}

WHISPER_TARGETS = ["q_proj", "k_proj", "v_proj", "out_proj", "fc1", "fc2"]  # encoder and decoder
# Each base: its repo, its transformers family, the languages it hears, the
# attention and feed-forward layers LoRA trains, and for Whisper the full-precision whisper.cpp file
# Fennec's catalog downloads, with its SHA256.
BASES = {
    "whisper-large-v3-turbo": {
        "repo": "openai/whisper-large-v3-turbo", "family": "whisper", "languages": WHISPER_LANGUAGES,
        "targets": WHISPER_TARGETS,
        "whispercpp": ("ggml-large-v3-turbo.bin", "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69"),
    },
    "whisper-large-v3": {
        "repo": "openai/whisper-large-v3", "family": "whisper", "languages": WHISPER_LANGUAGES,
        "targets": WHISPER_TARGETS,
        "whispercpp": ("ggml-large-v3.bin", "64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2"),
    },
    "voxtral-mini-3b": {  # Apache-2.0; 9.4 GB
        "repo": "mistralai/Voxtral-Mini-3B-2507", "family": "voxtral",
        "languages": ["en", "es", "fr", "pt", "hi", "de", "nl", "it"],  # its model card's
        "targets": WHISPER_TARGETS + ["o_proj", "gate_proj", "up_proj", "down_proj"],  # plus the language model
    },
}


def check_language(base: str, language: str) -> None:
    """A model is trained in one language: one `base` hears, written with spaces between words."""
    if language not in BASES[base]["languages"] or language in UNSPACED:
        raise ValueError(f"{base} can't be trained in '{language}': it doesn't hear it, or it is written without spaces.")


def package_format(trained: dict) -> dict:
    """A package's format and language, from its adapter's manifest: an English
    model stays format 1, which older Fennec apps read; another language's is
    format 2 with its `language` (an adapter from before languages is English)."""
    language = trained.get("language", "en")
    return {"format": 1} if language == "en" else {"format": 2, "language": language}


def hf_classes(entry: dict) -> tuple[Any, Any]:
    """transformers' (processor, model) classes, e.g. WhisperProcessor and WhisperForConditionalGeneration."""
    import transformers

    family = entry["family"].capitalize()
    return getattr(transformers, f"{family}Processor"), getattr(transformers, f"{family}ForConditionalGeneration")


def hf_inputs(entry: dict, processor: Any, samples: np.ndarray, language: str) -> Any:
    """The model's transcription request for 16 kHz mono samples: audio
    features for Whisper; for the audio LLMs, a prompt that ends where the
    transcript starts, with `language` forced."""
    if entry["family"] == "whisper":
        language = WHISPER_CODES.get(language, language)
        long_form = ({"truncation": False, "padding": "longest", "return_attention_mask": True}
                     if len(samples) > 30 * 16000 else {})
        return processor(samples, sampling_rate=16000, return_tensors="pt", **long_form)
    return processor.apply_transcription_request(audio=samples, language=language, sampling_rate=16000,
                                                 format="wav", model_id=entry["repo"], return_tensors="pt")


def hf_transcribe(entry: dict, model: Any, processor: Any, samples: np.ndarray, language: str) -> str:
    """Greedy decoding in `language`; scores the dev and held-out takes during fine-tuning."""
    import torch

    inputs = hf_inputs(entry, processor, samples, language).to(model.device, model.dtype)
    if entry["family"] == "whisper":
        language = WHISPER_CODES.get(language, language)
    with torch.no_grad():
        if entry["family"] == "whisper":
            if len(samples) > 30 * 16000:
                ids = model.generate(**inputs, language=language, task="transcribe", use_cache=True, return_timestamps=True)
            else:
                ids = model.generate(inputs.input_features, language=language, task="transcribe", use_cache=True)
        else:
            prompt = inputs["input_ids"].shape[1]
            ids = model.generate(**inputs, max_new_tokens=1024, do_sample=False, use_cache=True)[:, prompt:]
    return processor.batch_decode(ids, skip_special_tokens=True)[0].strip()
