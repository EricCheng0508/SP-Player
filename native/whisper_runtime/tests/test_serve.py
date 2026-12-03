import argparse
import asyncio
import io
import json
import os
from pathlib import Path
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
import wave

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import serve
import runtime_support
import numpy as np
from fastapi import UploadFile


class RuntimeTests(unittest.TestCase):
    def setUp(self):
        self.state = serve.STATE.copy()
        serve.STATE.update(model=Mock(), name="large-v3-turbo", device="cuda", vad_threshold=.5, min_silence_duration_ms=12000)
        self.info = SimpleNamespace(language="en", duration=5.)
        self.audio = np.zeros(16000 * 5, dtype=np.float32)

    def tearDown(self):
        serve.STATE.clear()
        serve.STATE.update(self.state)

    def transcribe(self, segments, **kwargs):
        serve.STATE["model"].transcribe.return_value = (iter(segments), self.info)
        file = UploadFile(filename="test.wav", file=io.BytesIO(b"audio"))
        with patch.object(serve, "decode_to_float32", return_value=(self.audio, 5.)):
            return asyncio.run(serve.transcriptions(file=file, model="large-v3-turbo", language=kwargs.get("language"), response_format=kwargs.get("response_format", "verbose_json"), prompt=kwargs.get("prompt"), temperature="0"))

    def test_exact_decoding_options_are_applied(self):
        result = self.transcribe([], language="en-US")
        args, options = serve.STATE["model"].transcribe.call_args
        self.assertIs(args[0], self.audio)
        self.assertEqual(options, {"language":"en", "beam_size":5, "vad_filter":True, "vad_parameters":{"threshold":.5,"min_silence_duration_ms":12000}, "condition_on_previous_text":False, "initial_prompt":None, "word_timestamps":True})
        self.assertEqual(result["segments"], [])

    def test_configured_baseline_reaches_model_and_health(self):
        serve.STATE.update(vad_threshold=.7, min_silence_duration_ms=400)
        self.transcribe([])
        self.assertEqual(serve.STATE["model"].transcribe.call_args.kwargs["vad_parameters"], {"threshold":.7,"min_silence_duration_ms":400})
        self.assertEqual(serve.health()["decoding"]["vad_threshold"], .7)
        self.assertEqual(serve.health()["decoding"]["min_silence_duration_ms"], 400)

    def test_health_has_truthful_readiness(self):
        self.assertTrue(serve.health()["ready"])
        self.assertEqual(serve.health()["runtime_version"], "whisper-context-v2")
        serve.STATE["model"] = None
        self.assertFalse(serve.health()["ready"])
        self.assertFalse(serve.health()["ok"])

    def test_unloaded_model_returns_503(self):
        serve.STATE["model"] = None
        file = UploadFile(filename="test.wav", file=io.BytesIO())
        result = asyncio.run(serve.transcriptions(file=file))
        self.assertEqual(result.status_code, 503)

    def test_cli_threshold_validation(self):
        for value in ("nan", "inf", "-inf", "0", "1", "-.1", "garbage"):
            with self.subTest(value=value), self.assertRaises(argparse.ArgumentTypeError):
                serve.vad_threshold(value)
        self.assertEqual(serve.vad_threshold(".5"), .5)

    def test_cli_silence_validation(self):
        for value in ("0", "399", "30001", "1.5", "nan"):
            with self.subTest(value=value), self.assertRaises(argparse.ArgumentTypeError):
                serve.silence_duration(value)
        self.assertEqual(serve.silence_duration("12000"), 12000)
        self.assertEqual(serve.silence_duration("400"), 400)

    def test_empty_text_is_not_inserted(self):
        result = self.transcribe([SimpleNamespace(text=" ", words=[], start=0., end=1.)])
        self.assertEqual(result["text"], "")
        self.assertEqual(result["segments"], [])

    def test_wordless_result_contract(self):
        result = self.transcribe([SimpleNamespace(text=" Original speech. ", words=[], start=1.2345, end=2.3456)])
        self.assertEqual(result["segments"], [{"id":0,"start":1.234,"end":2.346,"text":"Original speech."}])
        self.assertEqual(result["language"], "en")

    def test_words_refine_without_exposing_new_contract(self):
        words=[SimpleNamespace(word=" Original", start=1., end=1.5), SimpleNamespace(word=" speech.", start=1.5, end=2.)]
        result=self.transcribe([SimpleNamespace(text="Original speech.", words=words, start=0., end=3.)])
        self.assertEqual(result["segments"], [{"id":0,"start":1.,"end":2.,"text":"Original speech."}])
        self.assertNotIn("words", result["segments"][0])

    def test_text_response(self):
        result=self.transcribe([SimpleNamespace(text="Original speech.", words=[], start=1.,end=2.)],response_format="text")
        self.assertEqual(result.body, b"Original speech.")

    def test_decode_error_returns_400(self):
        file=UploadFile(filename="test.wav", file=io.BytesIO(b"bad"))
        with patch.object(serve,"decode_to_float32",side_effect=RuntimeError("decode error")):
            result=asyncio.run(serve.transcriptions(file=file))
        self.assertEqual(result.status_code,400)
        self.assertIn("decode error",json.loads(result.body)["error"]["message"])

    def test_lazy_model_error_returns_500(self):
        def broken():
            yield SimpleNamespace(text="Original speech.",words=[],start=0.,end=1.)
            raise RuntimeError("inference error")
        serve.STATE["model"].transcribe.return_value=(broken(),self.info)
        file=UploadFile(filename="test.wav",file=io.BytesIO())
        with patch.object(serve,"decode_to_float32",return_value=(self.audio,5.)):
            result=asyncio.run(serve.transcriptions(file=file,language=None,prompt=None))
        self.assertEqual(result.status_code,500)

    def test_cli_defaults_and_overrides(self):
        with patch.object(sys,"argv",["serve.py","--model","large-v3-turbo"]), patch.object(serve,"load_model"), patch.object(serve.uvicorn,"run"):
            serve.main()
        self.assertEqual(serve.STATE["min_silence_duration_ms"],12000)
        with patch.object(sys,"argv",["serve.py","--min-silence-duration-ms","400","--vad-threshold",".6"]), patch.object(serve,"load_model"), patch.object(serve.uvicorn,"run"):
            serve.main()
        self.assertEqual(serve.STATE["min_silence_duration_ms"],400)
        self.assertEqual(serve.STATE["vad_threshold"],.6)

    def test_decode_cleanup_and_hidden_ffmpeg(self):
        captured=[]
        def ffmpeg(args, **kwargs):
            captured.append((args,kwargs))
            with wave.open(args[-1],"wb") as wav:
                wav.setparams((1,2,16000,0,"NONE","not compressed"))
                wav.writeframes(b"\0\0"*160)
            return SimpleNamespace(returncode=0,stderr="")
        with patch.object(runtime_support,"find_ffmpeg",return_value="ffmpeg.exe"), patch.object(serve.subprocess,"run",side_effect=ffmpeg):
            audio,duration=serve.decode_to_float32(b"audio",".wav")
        self.assertEqual(len(audio),160)
        self.assertEqual(duration,.01)
        args,kwargs=captured[0]
        self.assertFalse(Path(args[-1]).exists())
        self.assertFalse(Path(args[args.index("-i")+1]).exists())
        self.assertEqual(kwargs["creationflags"],serve.subprocess.CREATE_NO_WINDOW if os.name=="nt" else 0)

    def test_decode_failure_cleanup(self):
        captured=[]
        def failed(args,**kwargs):
            captured.append(args)
            return SimpleNamespace(returncode=1,stderr="bad input")
        with patch.object(runtime_support,"find_ffmpeg",return_value="ffmpeg.exe"), patch.object(serve.subprocess,"run",side_effect=failed):
            with self.assertRaises(RuntimeError):
                serve.decode_to_float32(b"audio",".wav")
        self.assertFalse(Path(captured[0][captured[0].index("-i")+1]).exists())


    def test_json_version_does_not_load_model_or_start_server(self):
        output=io.StringIO()
        before=serve.STATE.copy()
        with patch.object(sys,"argv",["serve.py","--version-json"]), patch.object(sys,"stdout",output), patch.object(serve,"load_model") as load, patch.object(serve.uvicorn,"run") as server:
            serve.main()
        self.assertEqual(json.loads(output.getvalue()),serve.runtime_build_info())
        load.assert_not_called()
        server.assert_not_called()
        self.assertEqual(serve.STATE,before)

    def test_text_version_exits_before_model_load(self):
        output=io.StringIO()
        with patch.object(sys,"argv",["serve.py","--version"]), patch.object(sys,"stdout",output), patch.object(serve,"load_model") as load, patch.object(serve.uvicorn,"run") as server:
            with self.assertRaises(SystemExit) as result:
                serve.main()
        self.assertEqual(result.exception.code,0)
        self.assertEqual(output.getvalue().strip(),serve.RUNTIME_VERSION)
        load.assert_not_called()
        server.assert_not_called()

    def test_version_features_do_not_claim_model_readiness(self):
        info=serve.runtime_build_info()
        self.assertNotIn("ready",info)
        self.assertEqual(info["engine"],"faster-whisper")
        self.assertIn("standalone_version",info["features"])


if __name__=="__main__":
    unittest.main()
