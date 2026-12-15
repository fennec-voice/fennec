"""Text normalization for scoring dev and held-out takes."""

from __future__ import annotations

import re
import unicodedata
import warnings

# The package's compiled regex emits a one-time SyntaxWarning (invalid `\X`
# escape in a docstring/comment, not our code) -- harmless, so it's silenced
# at the import site rather than worked around.
with warnings.catch_warnings():
    warnings.simplefilter("ignore", SyntaxWarning)
    from whisper_normalizer.basic import BasicTextNormalizer
    from whisper_normalizer.english import EnglishTextNormalizer

# camelCase/PascalCase word boundaries: "getUserById" -> "get User By Id",
# "IDisposable" -> "I Disposable", "OOMKilled" -> "OOM Killed" ("CPUs" stays whole).
_CAMEL_BOUNDARY_RE = re.compile(r"(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z]{2,})")

_english_normalizer = EnglishTextNormalizer()
# Lowercases and removes punctuation, but keeps every letter's diacritics and
# marks (й, č, Hindi vowel signs), which tell words apart.
_basic_normalizer = BasicTextNormalizer(preserve_marks=True)


def normalize(text: str, language: str = "en") -> str:
    """Whisper's English text normalizer, or for any other language its basic
    one, plus splitting camelCase identifiers into words. Outside English, the
    text is composed (NFC) first, so a decomposed letter (E + ◌́) splits no
    word, and numbers said as words aren't turned into digits.

    `EnglishTextNormalizer` (the `whisper-normalizer` package, same one the
    Open ASR Leaderboard uses) lowercases, strips punctuation, joins spelled-
    out number runs into digits ("eighty eighty" -> "8080", "five twelve" ->
    "512", "forty two" -> "42"), and standardizes spelling/fillers along the
    way.
    """
    # Whisper's normalizer deletes anything in parentheses (meant for "(laughs)"
    # annotations), which would drop real words like "(a) roll back".
    if language != "en":
        text = unicodedata.normalize("NFC", text)
    text = _CAMEL_BOUNDARY_RE.sub(" ", text.replace("(", " ").replace(")", " "))
    if language != "en":
        return " ".join(_basic_normalizer(text).split())
    return " ".join(_english_normalizer(text).split())
