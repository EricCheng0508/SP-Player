from __future__ import annotations

import argparse
import json
import math
import os
from pathlib import Path
import subprocess
import tempfile
import time
from typing import Any
import wave

import runtime_support

runtime_support.bootstrap_runtime()

from fastapi import FastAPI, File, Form, UploadFile
from fastapi.responses import JSONResponse, PlainTextResponse
import numpy as np
import uvicorn

DEFAULT_VAD_THRESHOLD = 0.5
DEFAULT_MIN_SILENCE_DURATION_MS = 12000
RUNTIME_VERSION = "whisper-context-v2"
app = FastAPI(title="Local Whisper ASR", version="1.1")
STATE: dict[str, Any] = {
    "model": None, "name": "", "device": "", "compute": "",
    "vad_threshold": DEFAULT_VAD_THRESHOLD,
    "min_silence_duration_ms": DEFAULT_MIN_SILENCE_DURATION_MS,
}


def vad_threshold(value: str) -> float:
    try:
        threshold = float(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError("VAD threshold must be a number") from exc
    if not math.isfinite(threshold) or not 0 < threshold < 1:
        raise argparse.ArgumentTypeError("VAD threshold must be between 0 and 1")
    return threshold


def silence_duration(value: str) -> int:
    try:
        duration = int(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError("Silence duration must be an integer") from exc
    if not 400 <= duration <= 30000:
        raise argparse.ArgumentTypeError("Silence duration must be 400..30000 ms")
    return duration


def load_model(name: str, device: str, compute: str) -> None:
    from faster_whisper import WhisperModel
    device = "cuda" if device == "auto" else device
    compute = compute or ("float16" if device == "cuda" else "int8")
    try:
        model = WhisperModel(name, device=device, compute_type=compute)
    except Exception as exc:
        if device != "cuda":
            raise
        print(f"[warn] CUDA model load failed ({exc}); using CPU int8", flush=True)
        device, compute = "cpu", "int8"
        model = WhisperModel(name, device=device, compute_type=compute)
    STATE.update(model=model, name=name, device=device, compute=compute)


def decode_to_float32(raw: bytes, suffix: str) -> tuple[np.ndarray, float]:
    ffmpeg = runtime_support.find_ffmpeg()
    if not ffmpeg:
        raise RuntimeError("FFmpeg is missing")
    with tempfile.TemporaryDirectory(prefix="sp_asr_") as directory:
        source = Path(directory) / ("input" + suffix)
        output = Path(directory) / "output.wav"
        source.write_bytes(raw)
        args = [
            ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
            "-i", str(source), "-vn", "-af", "aformat=sample_fmts=s16:channel_layouts=mono",
            "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", str(output),
        ]
        process = subprocess.run(
            args, capture_output=True, text=True, encoding="utf-8", errors="replace",
            creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0,
        )
        if process.returncode != 0 or not output.is_file():
            raise RuntimeError(f"FFmpeg decoding failed: {process.stderr.strip()[:300]}")
        with wave.open(str(output), "rb") as wav:
            frames = wav.readframes(wav.getnframes())
            rate = wav.getframerate()
        audio = np.frombuffer(frames, dtype=np.int16).astype(np.float32) / 32768.0
        return audio, len(audio) / float(rate or 16000)


def decoding_profile() -> dict[str, Any]:
    return {
        "vad_filter": True,
        "vad_threshold": STATE["vad_threshold"],
        "min_silence_duration_ms": STATE["min_silence_duration_ms"],
        "beam_size": 5,
        "condition_on_previous_text": False,
    }


def transcribe_options(language: str | None, prompt: str | None) -> dict[str, Any]:
    return {
        "language": language, "beam_size": 5, "vad_filter": True,
        "vad_parameters": {
            "threshold": STATE["vad_threshold"],
            "min_silence_duration_ms": STATE["min_silence_duration_ms"],
        },
        "condition_on_previous_text": False,
        "initial_prompt": prompt or None,
        "word_timestamps": True,
    }


@app.get("/health")
def health() -> dict[str, Any]:
    ready = STATE["model"] is not None
    return {
        "ok": ready, "ready": ready, "model": STATE["name"],
        "device": STATE["device"],
        **runtime_build_info(), "decoding": decoding_profile(),
    }


@app.get("/v1/models")
def models() -> dict[str, Any]:
    name = STATE["name"] or "large-v3-turbo"
    return {"object": "list", "data": [{"id": name, "object": "model", "owned_by": "local"}]}


@app.post("/v1/audio/transcriptions")
async def transcriptions(
    file: UploadFile = File(...),
    model: str = Form(default=""),
    language: str | None = Form(default=None),
    response_format: str = Form(default="json"),
    prompt: str | None = Form(default=None),
    temperature: str = Form(default="0"),
):
    if STATE["model"] is None:
        return JSONResponse({"error": {"message": "Model is not loaded"}}, status_code=503)
    raw = await file.read()
    suffix = Path(file.filename or "audio.wav").suffix or ".wav"
    started = time.monotonic()
    try:
        audio, duration = decode_to_float32(raw, suffix)
    except Exception as exc:
        return JSONResponse({"error": {"message": str(exc)}}, status_code=400)
    lang = (language or "").strip() or None
    if lang and "-" in lang:
        lang = lang.split("-")[0]
    try:
        iterator, info = STATE["model"].transcribe(audio, **transcribe_options(lang, prompt))
        raw_segments = []
        for segment in iterator:
            text = segment.text.strip()
            if not text:
                continue
            words = []
            for word in segment.words or ():
                token = (word.word or "").strip()
                if token and word.start is not None and word.end is not None:
                    words.append({"text": token, "start": float(word.start), "end": float(word.end)})
            raw_segments.append({
                "start": words[0]["start"] if words else segment.start,
                "end": words[-1]["end"] if words else segment.end,
                "text": text, "words": words,
            })
        segments = runtime_support.refine_segments(raw_segments)
        for i, segment in enumerate(segments):
            segment["id"] = i
            segment["start"] = round(segment["start"], 3)
            segment["end"] = round(segment["end"], 3)
    except Exception as exc:
        return JSONResponse({"error": {"message": f"Recognition failed: {exc}"}}, status_code=500)
    text = " ".join(segment["text"] for segment in segments).strip()
    print(f"[asr] {duration:.0f}s -> {len(segments)} segments in {time.monotonic() - started:.1f}s", flush=True)
    if response_format == "text":
        return PlainTextResponse(text)
    return {
        "text": text, "language": getattr(info, "language", None) or lang or "en",
        "duration": round(info.duration or duration, 3), "model": STATE["name"],
        "segments": segments,
    }


def runtime_build_info() -> dict[str, Any]:
    return {
        "runtime_version": RUNTIME_VERSION, "engine": "faster-whisper",
        "protocol": 1, "features": ["standalone_version", "quiet_speech_context"],
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=8000)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--model", default=os.environ.get("ASR_MODEL", "large-v3-turbo"))
    parser.add_argument("--device", default="auto", choices=["auto", "cuda", "cpu"])
    parser.add_argument("--compute", default="")
    parser.add_argument("--vad-threshold", type=vad_threshold, default=DEFAULT_VAD_THRESHOLD)
    parser.add_argument("--min-silence-duration-ms", type=silence_duration, default=DEFAULT_MIN_SILENCE_DURATION_MS)
    parser.add_argument("--version", action="version", version=RUNTIME_VERSION)
    parser.add_argument("--version-json", action="store_true")
    args = parser.parse_args()
    if args.version_json:
        print(json.dumps(runtime_build_info()), flush=True)
        return
    STATE.update(vad_threshold=args.vad_threshold, min_silence_duration_ms=args.min_silence_duration_ms)
    load_model(args.model, args.device, args.compute)
    uvicorn.run(app, host=args.host, port=args.port, log_level="warning")


if __name__ == "__main__":
    main()
