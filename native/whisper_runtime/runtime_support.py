from __future__ import annotations

import os
from pathlib import Path
import shutil
import sys

_DLL_HANDLES = []
ROOT = Path(sys.executable if getattr(sys, "frozen", False) else __file__).resolve().parent


def bootstrap_runtime() -> None:
    base = Path(getattr(sys, "_MEIPASS", ROOT)) if getattr(sys, "frozen", False) else Path(sys.prefix) / "Lib" / "site-packages"
    for sub in ("cublas/bin", "cudnn/bin", "cuda_nvrtc/bin"):
        directory = base / "nvidia" / sub
        if directory.is_dir():
            if hasattr(os, "add_dll_directory"):
                _DLL_HANDLES.append(os.add_dll_directory(str(directory)))
            os.environ["PATH"] = str(directory) + os.pathsep + os.environ.get("PATH", "")
    os.environ.setdefault("HF_HUB_DISABLE_SYMLINKS_WARNING", "1")


def find_ffmpeg() -> str | None:
    for candidate in (os.environ.get("FFMPEG"), str(ROOT / "ffmpeg.exe"), str(ROOT / "ffmpeg"), shutil.which("ffmpeg")):
        if candidate and Path(candidate).is_file():
            return candidate
    try:
        import imageio_ffmpeg
        candidate = imageio_ffmpeg.get_ffmpeg_exe()
        return candidate if Path(candidate).is_file() else None
    except (ImportError, RuntimeError):
        return None


_CJK_RANGES = (
    ("\u2e80", "\u303f"), ("\u3040", "\u30ff"), ("\u3400", "\u4dbf"),
    ("\u4e00", "\u9fff"), ("\uac00", "\ud7af"), ("\uf900", "\ufaff"),
)
SENT_END_CHARS = ".!?。！？…"
SOFT_SPLIT_PUNCT = ",，;；:：、"
MAX_SUB_SECONDS = 8.0
MAX_SUB_CHARS = 84
PAUSE_BOUNDARY = 1.5
ABBREV_WORDS = frozenset(
    "mr. mrs. ms. dr. prof. rev. hon. col. gen. capt. lt. sgt. cpl. st. no. vs. jr. sr. "
    "etc. e.g. i.e. est. approx. dept. apt. ave. blvd. inc. ltd. co. corp. fig. cf. al.".split()
)


def _is_cjk(ch: str) -> bool:
    return any(lo <= ch <= hi for lo, hi in _CJK_RANGES)


def _join_word_texts(words: list[dict]) -> str:
    no_space_before = set(",.:;!?…)]}’”%、，。：；？！—")
    no_space_after = set("([{‘“")
    text = ""
    for word in words:
        token = word["text"].strip()
        if not token:
            continue
        if not text:
            text = token
            continue
        a, b = text[-1], token[0]
        if _is_cjk(a) or _is_cjk(b) or a in no_space_after or b in no_space_before:
            text += token
        else:
            text += " " + token
    return text.strip()


def refine_segments(raw_segments: list[dict]) -> list[dict]:
    fallback = [{"start": r["start"], "end": r["end"], "text": r["text"]} for r in raw_segments]
    words: list[dict] = []
    for raw in raw_segments:
        words.extend(raw.get("words") or [])
    if not words:
        return fallback
    subs: list[dict] = []
    cur: list[dict] = []

    def flush_all() -> None:
        nonlocal cur
        if cur:
            subs.append({"start": cur[0]["start"], "end": cur[-1]["end"], "text": _join_word_texts(cur)})
            cur = []

    def flush_upto(k: int) -> None:
        nonlocal cur
        if 0 < k <= len(cur):
            part = cur[:k]
            subs.append({"start": part[0]["start"], "end": part[-1]["end"], "text": _join_word_texts(part)})
            cur = cur[k:]

    for i, word in enumerate(words):
        cur.append(word)
        nxt = words[i + 1] if i + 1 < len(words) else None
        if nxt is None:
            flush_all()
            break
        text = word["text"].rstrip()
        last = text[-1] if text else ""
        gap = nxt["start"] - word["end"]
        ends_sentence = last in SENT_END_CHARS and not (last == "." and text.lower() in ABBREV_WORDS)
        if ends_sentence or gap > PAUSE_BOUNDARY:
            flush_all()
            continue
        cur_secs = cur[-1]["end"] - cur[0]["start"]
        cur_chars = sum(len(x["text"].strip()) for x in cur)
        if cur_secs > MAX_SUB_SECONDS or cur_chars > MAX_SUB_CHARS:
            cut = next((j for j in range(len(cur) - 2, -1, -1) if cur[j]["text"].rstrip()[-1:] in SOFT_SPLIT_PUNCT), None)
            if cut is not None:
                flush_upto(cut + 1)
            else:
                flush_all()
    flush_all()
    return _merge_orphans(subs)


def _merge_orphans(subs: list[dict]) -> list[dict]:
    while len(subs) > 1:
        i = next((k for k, sub in enumerate(subs) if len(sub["text"]) <= 4), -1)
        if i < 0:
            break
        prev_gap = subs[i]["start"] - subs[i - 1]["end"] if i > 0 else float("inf")
        next_gap = subs[i + 1]["start"] - subs[i]["end"] if i + 1 < len(subs) else float("inf")
        j = i - 1 if prev_gap <= next_gap else i + 1
        a, b = (subs[i], subs[j]) if j > i else (subs[j], subs[i])
        subs[j] = {"start": a["start"], "end": b["end"], "text": _join_word_texts([{"text": a["text"]}, {"text": b["text"]}])}
        del subs[i]
    return subs
