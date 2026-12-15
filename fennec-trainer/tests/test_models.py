"""fennec_trainer.models: how the bases are run, with stub models and no downloads."""

from __future__ import annotations

import numpy as np
import pytest

from fennec_trainer import models


@pytest.mark.parametrize("seconds", [1, 30, 31, 72])
def test_whisper_keeps_long_audio_and_uses_native_long_form_generation(seconds):
    torch = pytest.importorskip("torch")
    from transformers import WhisperFeatureExtractor

    # Real preprocessing catches the old silent 30-second truncation, while
    # the model stub keeps this offline and independent of model downloads.
    extractor = WhisperFeatureExtractor()
    seen = {}

    class Processor:
        def __call__(self, samples, **kwargs):
            return extractor(samples, **kwargs)

        def batch_decode(self, ids, **kwargs):
            return ["complete transcript"]

    class Model:
        device = torch.device("cpu")
        dtype = torch.float32

        def generate(self, *args, **kwargs):
            features = args[0] if args else kwargs["input_features"]
            seen.update(frames=features.shape[-1], **kwargs)
            return torch.tensor([[1, 2]])

    assert models.hf_transcribe(models.BASES["whisper-large-v3-turbo"], Model(), Processor(), np.zeros(seconds * 16000, dtype=np.float32), "bg") == "complete transcript"
    assert seen["language"] == "bg" and seen["task"] == "transcribe"  # the take's language, forced
    if seconds <= 30:
        assert seen["frames"] == 3000
        assert "return_timestamps" not in seen and "attention_mask" not in seen
    else:
        assert seen["frames"] == seconds * 100
        assert seen["return_timestamps"] is True
        assert seen["attention_mask"].shape[-1] == seconds * 100
    models.hf_transcribe(models.BASES["whisper-large-v3"], Model(), Processor(), np.zeros(16000, dtype=np.float32), "nb")
    assert seen["language"] == "no"  # Norwegian Bokmål, asked in Whisper's own code


def test_every_base_is_a_hugging_face_model_with_a_family():
    assert set(models.BASES) == {"whisper-large-v3-turbo", "whisper-large-v3", "voxtral-mini-3b"}
    assert {b: e["family"] for b, e in models.BASES.items() if "whispercpp" in e} == {
        "whisper-large-v3-turbo": "whisper", "whisper-large-v3": "whisper"}
    assert models.BASES["voxtral-mini-3b"]["family"] == "voxtral"
    assert models.adapter_dir("whisper-large-v3-turbo", "v1") == models.MODELS_DIR / "finetunes/whisper-large-v3-turbo/v1"


def test_a_model_is_trained_only_in_a_language_its_base_hears_written_with_spaces():
    for base in ("whisper-large-v3", "whisper-large-v3-turbo"):
        for language in ("en", "bg", "cs", "hi", "el", "uk", "nb", "jv"):
            models.check_language(base, language)
    models.check_language("voxtral-mini-3b", "fr")
    for base, language in (("voxtral-mini-3b", "bg"), ("whisper-large-v3", "ja"), ("whisper-large-v3", "yue"),
                           ("whisper-large-v3", "tlh"), ("whisper-large-v3", "mixed")):
        with pytest.raises(ValueError, match="can't be trained"):
            models.check_language(base, language)


def test_whispers_languages_are_its_tokenizers():
    pytest.importorskip("transformers")
    from transformers.models.whisper.tokenization_whisper import LANGUAGES

    # Its tokenizer's codes, then the other codes some catalogs use, which ask Whisper in its own.
    assert models.WHISPER_LANGUAGES == list(LANGUAGES) + list(models.WHISPER_CODES) and models.UNSPACED <= set(LANGUAGES)
    assert set(models.WHISPER_CODES.values()) <= set(LANGUAGES)
