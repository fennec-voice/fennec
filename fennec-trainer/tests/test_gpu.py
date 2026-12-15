"""Training and the Voxtral export on a rented GPU (fennec_trainer/gpu.py,
docs/fine-tuning.md) against a fake Modal volume: what is uploaded, fetching a
run that finished after the connection dropped, and checking a download."""

from __future__ import annotations

import hashlib
import io
import json
import shutil
import subprocess
import sys
from contextlib import nullcontext
from types import SimpleNamespace

import pytest
import soundfile as sf

from fennec_trainer import export, gpu, models

from .conftest import distinct_texts, write_export


@pytest.mark.parametrize("corrupt", [False, True])
def test_voxtral_export_checks_download_before_publishing(volume, monkeypatch, corrupt):
    adapter = models.adapter_dir("voxtral-mini-3b", "personal")
    adapter.mkdir(parents=True)
    for name in ("adapter_config.json", "adapter_model.safetensors", "manifest.json"):
        (adapter / name).write_bytes(b"fixture")
    payload = b"native model fixture"
    manifest = {"format": 1, "files": [{"path": "model.gguf", "bytes": len(payload),
                                       "sha256": hashlib.sha256(payload).hexdigest()}]}
    remote = "models/fennec/voxtral-mini-3b-personal.fennecmodel/model.gguf"
    volume.files[remote] = b"broken" if corrupt else payload
    volume.files[remote.replace("model.gguf", "manifest.json")] = json.dumps(manifest).encode()
    calls = []
    monkeypatch.setattr(gpu.app, "run", lambda **kw: nullcontext())
    monkeypatch.setattr(gpu, "_export_voxtral", SimpleNamespace(remote=lambda name: calls.append(name) or manifest))
    package = models.MODELS_DIR / "fennec/voxtral-mini-3b-personal.fennecmodel"
    if corrupt:
        with pytest.raises(ValueError, match="verification"):
            gpu.export_voxtral("personal")
        assert not package.exists()
    else:
        assert gpu.export_voxtral("personal") == package
        assert (package / "model.gguf").read_bytes() == payload
        assert json.loads((package / "manifest.json").read_text()) == manifest
        with pytest.raises(ValueError, match="never overwritten"):
            gpu.export_voxtral("personal")
    assert calls == ["personal"]
    assert volume.files["models/finetunes/voxtral-mini-3b/personal/adapter_model.safetensors"] == b"fixture"


def test_voxtral_export_rejects_unsafe_names_before_remote_access(volume):
    with pytest.raises(ValueError, match="Invalid adapter name"):
        gpu.export_voxtral("../escape")
    assert not volume.files


def test_training_uploads_the_selected_takes_and_runs_remotely(tmp_path, volume, monkeypatch):
    cycle = iter(["dev", "heldout", "train", "train"])
    monkeypatch.setattr(export, "_slice", lambda text, language="en": next(cycle))
    root = write_export(tmp_path / "export", [{"text": t} for t in distinct_texts(4)])
    calls = []
    monkeypatch.setattr(gpu.app, "run", lambda **kw: nullcontext())
    monkeypatch.setattr(gpu, "_train", SimpleNamespace(remote=lambda *args: calls.append(args) or {"trial": True}))
    assert gpu.train(root, "voxtral-mini-3b", "v1", trial_steps=1, log=lambda line: None) == {"trial": True}

    run = "data/voxtral-mini-3b-v1"
    selection = json.loads(volume.files[f"{run}/takes.json"])
    assert [[t["id"] for t in selection[k]] for k in ("train", "dev", "heldout")] == [["d2", "d3"], ["d0"], ["d1"]]
    assert selection["export"]["path"] == str(root) and len(selection["export"]["manifest_sha256"]) == 64
    assert sorted(volume.files) == sorted([f"{run}/takes.json"] + [f"{run}/d{i}.wav" for i in range(4)])
    assert sf.info(io.BytesIO(volume.files[f"{run}/d0.wav"])).samplerate == 16000
    assert calls == [("voxtral-mini-3b", "v1", {"trial_steps": 1})]


def test_training_in_a_language_uploads_only_its_dictations(tmp_path, volume, monkeypatch):
    cycle = iter(["dev", "heldout", "train", "train"])
    monkeypatch.setattr(export, "_slice", lambda text, language="en": next(cycle))
    texts = distinct_texts(6)
    root = write_export(tmp_path / "export", [{"text": t, "language": "en" if i in (1, 4) else "bg"} for i, t in enumerate(texts)], format=2)
    monkeypatch.setattr(gpu.app, "run", lambda **kw: nullcontext())
    monkeypatch.setattr(gpu, "_train", SimpleNamespace(remote=lambda *args: {"trial": True}))
    gpu.train(root, "whisper-large-v3", "v1", language="bg", trial_steps=1, log=lambda line: None)
    selection = json.loads(volume.files["data/whisper-large-v3-v1/takes.json"])
    assert selection["language"] == "bg" and selection["skipped"]["other_languages"] == 2
    assert sorted(t["id"] for k in ("train", "dev", "heldout") for t in selection[k]) == ["d0", "d2", "d3", "d5"]
    # A language the base doesn't hear is refused before anything is read or sent.
    with pytest.raises(ValueError, match="can't be trained in 'bg'"):
        gpu.train(root, "voxtral-mini-3b", "v2", language="bg")


def test_a_run_that_finished_remotely_is_fetched_not_retrained(tmp_path, volume, monkeypatch):
    texts = distinct_texts(4)
    monkeypatch.setattr(export, "_slice", lambda text, language="en": {texts[0]: "dev", texts[1]: "heldout"}.get(text, "train"))
    root = write_export(tmp_path / "export", [{"text": t} for t in texts])
    remote = "models/finetunes/voxtral-mini-3b/v1"
    volume.files[f"{remote}/adapter_config.json"] = b"{}"
    with pytest.raises(ValueError, match="still training"):
        gpu.train(root, "voxtral-mini-3b", "v1")

    manifest = {"name": "v1", "export": {"manifest_sha256": export.fingerprint(root)}}
    volume.files[f"{remote}/manifest.json"] = json.dumps(manifest).encode()
    assert gpu.train(root, "voxtral-mini-3b", "v1", log=lambda m: None) == manifest
    local = models.adapter_dir("voxtral-mini-3b", "v1")
    assert (local / "adapter_config.json").read_text() == "{}"
    assert not local.with_name("v1.partial").exists()
    assert gpu.train(root, "voxtral-mini-3b", "v1", log=lambda m: None) == manifest  # downloaded: never retrained
    assert not any(f.startswith("data/") for f in volume.files)  # a finished run is never sent again
    # An adapter from before languages is English: it never resumes as another language's.
    with pytest.raises(ValueError, match="was trained in 'en'"):
        gpu.train(root, "voxtral-mini-3b", "v1", language="fr", log=lambda m: None)


def test_another_languages_adapter_resumes_only_in_its_language(tmp_path, volume, monkeypatch):
    root = write_export(tmp_path / "export", [{"text": t, "language": "fr"} for t in distinct_texts(4)], format=2)
    manifest = {"name": "v1", "language": "fr", "export": {"manifest_sha256": export.fingerprint(root)}}
    volume.files["models/finetunes/voxtral-mini-3b/v1/manifest.json"] = json.dumps(manifest).encode()
    assert gpu.train(root, "voxtral-mini-3b", "v1", language="fr", log=lambda m: None) == manifest
    for language in ("en", "es"):
        with pytest.raises(ValueError, match="was trained in 'fr'"):
            gpu.train(root, "voxtral-mini-3b", "v1", language=language, log=lambda m: None)


def test_a_fresh_run_that_comes_back_in_another_language_is_refused(tmp_path, volume, monkeypatch):
    # Another run of the same name finished first, in French: its adapter is never taken for this English one's.
    cycle = iter(["dev", "heldout", "train", "train"])
    monkeypatch.setattr(export, "_slice", lambda text, language="en": next(cycle))
    root = write_export(tmp_path / "export", [{"text": t} for t in distinct_texts(4)])
    monkeypatch.setattr(gpu.app, "run", lambda **kw: nullcontext())
    other = {"name": "v1", "language": "fr", "export": {"manifest_sha256": export.fingerprint(root)}}

    def finished(*args):
        volume.files["models/finetunes/voxtral-mini-3b/v1/manifest.json"] = json.dumps(other).encode()
    monkeypatch.setattr(gpu, "_train", SimpleNamespace(remote=finished))
    with pytest.raises(ValueError, match="another export or language"):
        gpu.train(root, "voxtral-mini-3b", "v1", log=lambda m: None)


def test_the_container_imports_gpu_and_server_without_uv_lock(tmp_path):
    """Modal's container gets only the `fennec_trainer` package, no uv.lock."""
    shutil.copytree(gpu.__file__.removesuffix("/gpu.py"), tmp_path / "fennec_trainer", ignore=shutil.ignore_patterns("__pycache__"))
    in_container = "import modal; modal.is_local = lambda: False"
    subprocess.run([sys.executable, "-c", f"{in_container}; import fennec_trainer.gpu, fennec_trainer.server"], cwd=tmp_path, check=True)
