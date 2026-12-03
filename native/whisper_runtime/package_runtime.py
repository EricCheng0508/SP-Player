"""Package a frozen runtime and emit exact, reproducible release metadata."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess
import zipfile


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def package(source, output):
    source = source.resolve(strict=True)
    executable = source / "sp-asr-server.exe"
    flags = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
    probe = subprocess.run(
        [str(executable), "--version-json"], capture_output=True,
        timeout=15, check=True, creationflags=flags,
    )
    if len(probe.stdout) > 8192:
        raise ValueError("Unbounded runtime version output")
    info = json.loads(probe.stdout)
    version = info["runtime_version"]
    if info["engine"] != "faster-whisper" or info["protocol"] != 1:
        raise ValueError("Unexpected runtime protocol")
    if not version.startswith("whisper-context-") or not all(
        c.isalnum() or c in "-._" for c in version
    ):
        raise ValueError("Unsafe runtime version")
    files = sorted(source.rglob("*"))
    records = {}
    for path in files:
        if path.is_symlink() or path.is_junction():
            raise ValueError(f"Links are not allowed: {path}")
        if not path.is_file():
            continue
        relative = path.relative_to(source).as_posix()
        if relative.split("/")[0] in {"components", "recordings", "logs", "asr-models"}:
            raise ValueError(f"User/model data is not allowed: {relative}")
        if path.suffix.lower() in {".sqlite", ".sqlite3", ".safetensors"} or path.name == "model.bin":
            raise ValueError(f"Model/private data is not allowed: {relative}")
        records[f"sp-asr-server/{relative}"] = {
            "size": path.stat().st_size, "sha256": digest(path),
        }
    output.mkdir(parents=True, exist_ok=True)
    archive = output / f"sp-asr-server-{version}-windows-x64.zip"
    temporary = archive.with_suffix(".zip.tmp")
    try:
        with zipfile.ZipFile(temporary, "w", compression=zipfile.ZIP_DEFLATED,
                             compresslevel=6, allowZip64=True) as target:
            for name in records:
                path = source / name.removeprefix("sp-asr-server/")
                entry = zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0))
                entry.compress_type = zipfile.ZIP_DEFLATED
                entry.external_attr = (stat.S_IFREG | 0o644) << 16
                with path.open("rb") as src, target.open(entry, "w", force_zip64=True) as dst:
                    while chunk := src.read(1024 * 1024):
                        dst.write(chunk)
        with zipfile.ZipFile(temporary) as packed:
            if set(packed.namelist()) != set(records):
                raise ValueError("Archive inventory mismatch")
            for name, record in records.items():
                with packed.open(name) as stream:
                    actual = hashlib.file_digest(stream, "sha256").hexdigest()
                if actual != record["sha256"] or packed.getinfo(name).file_size != record["size"]:
                    raise ValueError(f"Archive content mismatch: {name}")
        if temporary.stat().st_size >= 2 * 1024 ** 3:
            raise ValueError("Archive exceeds GitHub's 2 GiB asset limit")
        temporary.replace(archive)
    finally:
        temporary.unlink(missing_ok=True)
    release = {
        "schema": 1, "component": "asrRuntime", "platform": "windows-x64",
        "runtime_version": version, "archive": archive.name,
        "size": archive.stat().st_size, "sha256": digest(archive),
        "executable": "sp-asr-server/sp-asr-server.exe",
        "executable_sha256": digest(executable),
        "unpacked_bytes": sum(item["size"] for item in records.values()),
    }
    (output / "whisper-runtime-release.json").write_text(
        json.dumps(release, indent=2) + "\n", encoding="utf-8",
    )
    (output / "runtime-content-report.json").write_text(
        json.dumps({"version": info, "files": records, "release": release}, indent=2) + "\n",
        encoding="utf-8",
    )
    print(json.dumps(release, indent=2))
    return release


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    package(args.source, args.output)
