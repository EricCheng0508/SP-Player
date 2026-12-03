import glob
from pathlib import Path
import sys
from PyInstaller.utils.hooks import collect_all

root = Path(SPECPATH)
datas, binaries, hiddenimports = [], [], []
for package in ("faster_whisper", "ctranslate2", "tokenizers", "av", "onnxruntime", "huggingface_hub", "imageio_ffmpeg"):
    data, binary, hidden = collect_all(package)
    datas.extend(data)
    binaries.extend(binary)
    hiddenimports.extend(hidden)
site = Path(sys.prefix) / "Lib" / "site-packages"
for sub in ("cublas", "cudnn", "cuda_nvrtc"):
    for dll in glob.glob(str(site / "nvidia" / sub / "bin" / "*.dll")):
        binaries.append((dll, f"nvidia/{sub}/bin"))
a = Analysis(
    [str(root / "serve.py")], pathex=[str(root)], binaries=binaries, datas=datas,
    hiddenimports=hiddenimports + ["runtime_support", "uvicorn.logging", "uvicorn.loops.auto", "uvicorn.protocols.http.auto"],
    hookspath=[], runtime_hooks=[],
    excludes=["torch", "torchvision", "torchaudio", "tkinter", "matplotlib", "PIL", "PyQt5", "jupyter", "IPython", "pytest"],
    noarchive=False,
)
pyz = PYZ(a.pure)
exe = EXE(pyz, a.scripts, [], exclude_binaries=True, name="sp-asr-server", debug=False, console=True, icon=None)
coll = COLLECT(exe, a.binaries, a.datas, strip=False, upx=False, name="sp-asr-server")
