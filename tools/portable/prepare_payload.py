"""Build a reproducible authenticated tar.xz of a Windows release artifact.
No network access. Keep all upstream files/notices except packaging wrappers.
"""
from pathlib import Path
import argparse
import hashlib
import io
import os
import re
import stat
import tarfile
import time

SKIP = {
    "START-MTT.cmd",
    "READ-ME-FIRST-KR.txt",
    "SHA256SUMS.txt",
}
FORBIDDEN = {
    "libmpv-2.dll", "libmpv.dll", "malgun.ttf", "malgunbd.ttf",
    "segoeui.ttf", "seguiemj.ttf", "seguivar.ttf",
}
PUBLIC_EXECUTABLES = {"mtt-file-manager.exe": "BDExplorer.exe",
                      "mtt-search-service.exe": "BDExplorerSearchService.exe"}
REQUIRED = {*PUBLIC_EXECUTABLES.values(), "pdfium.dll", "LICENSE",
            "NOTICE", "THIRD_PARTY_NOTICES.md"}
RESERVED = re.compile(r"^(?:CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])$", re.I)

def sha256(path):
    sha = hashlib.sha256()
    with open(path, "rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            sha.update(block)
    return sha.hexdigest()

def validate(name):
    if len(name) > 200:
        raise ValueError("Payload name too long: " + name)
    for part in name.split("/"):
        if (not re.fullmatch(r"[A-Za-z0-9_. -]+", part)
                or part in {".", ".."}
                or part[0] == " " or part[-1] in " ."
                or RESERVED.match(part.split(".")[0])):
            raise ValueError("Unsafe Windows path: " + name)

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("release_directory", type=Path)
    parser.add_argument("output_directory", type=Path)
    args = parser.parse_args()
    source = args.release_directory.resolve(strict=True)
    out = args.output_directory.resolve()
    if source == out or source in out.parents:
        raise ValueError("Output must be outside release directory")
    out.mkdir(parents=True, exist_ok=True)
    result = {}
    paths = {}
    names = set()
    started = time.monotonic()
    for path in sorted(source.rglob("*")):
        if path.is_symlink():
            raise ValueError("Symlink in input: " + str(path))
        info = path.lstat()
        if getattr(info, "st_file_attributes", 0) & 0x400:
            raise ValueError("Reparse point in input: " + str(path))
        if path.is_dir():
            continue
        if not stat.S_ISREG(info.st_mode):
            raise ValueError("Not a regular file: " + str(path))
        name = path.relative_to(source).as_posix()
        if name in SKIP:
            continue
        # Cargo target names are internal. Brand the extracted files without changing their bytes.
        name = PUBLIC_EXECUTABLES.get(name, name)
        validate(name)
        if path.name.casefold() in FORBIDDEN:
            raise ValueError("Optional/proprietary runtime must not be bundled: " + name)
        if name.casefold() in names:
            raise ValueError("Duplicate Windows path: " + name)
        names.add(name.casefold())
        result[name] = (sha256(path), info.st_size)
        paths[name] = path
    missing = REQUIRED - result.keys()
    if missing:
        raise ValueError("Missing required files: " + ", ".join(sorted(missing)))
    docs = ("\ufeffBD Explorer portable (Windows 11 x64)\r\n\r\n"
            "This executable includes a genuine tar.xz payload, but no libmpv DLL.\r\n"
            "Explorer and related local features do not need internet. Video playback and\r\n"
            "some video thumbnails require the separate optional mpv runtime. Use the\r\n"
            "multi-file ZIP with its original verified first-run downloader for those features.\r\n"
            "A preinstalled Microsoft Visual C++ x64 runtime is required. If missing,\r\n"
            "https://aka.ms/vc14/vc_redist.x64.exe is Microsoft's official installer.\r\n"
            "BD Explorer always requests administrator rights. Its verified payload is extracted\r\n"
            "to an administrator-only ProgramData cache; existing preferences remain unchanged.\r\n"
            "Do not add arbitrary DLLs to the immutable portable cache.\r\n"
            "All upstream license notices are retained in this directory.\r\n").encode("utf-8")
    docname = "PORTABLE-READ-ME.txt"
    if docname.casefold() in names:
        raise ValueError("Readme collision")
    result[docname] = (hashlib.sha256(docs).hexdigest(), len(docs))
    archive = out / "payload.tar.xz"
    manifest = out / "payload.manifest"
    with tarfile.open(archive, "w:xz", format=tarfile.USTAR_FORMAT, preset=6) as tar:
        for name in sorted(result):
            item = tarfile.TarInfo(name)
            item.size = result[name][1]
            item.mode = 0o644
            item.mtime = 0
            if name == docname:
                tar.addfile(item, io.BytesIO(docs))
            else:
                with open(paths[name], "rb") as stream:
                    tar.addfile(item, stream)
    # Re-read the generated archive. Exact manifest bytes must match archive
    # bytes, not merely the source before compression.
    archive_hash = sha256(archive)
    with tarfile.open(archive, "r:xz") as tar:
        verified = set()
        for member in tar:
            validate(member.name)
            if not member.isfile() or member.name in verified:
                raise ValueError("Bad archive member: " + member.name)
            with tar.extractfile(member) as stream:
                digest = hashlib.sha256(stream.read()).hexdigest()
            if result.get(member.name) != (digest, member.size):
                raise ValueError("Corrupt archive member: " + member.name)
            verified.add(member.name)
        assert verified == result.keys()
    with manifest.open("w", encoding="utf-8", newline="\n") as stream:
        stream.write("MTT-PORTABLE-V1\n")
        stream.write(f"{archive_hash}\t{archive.stat().st_size}\n")
        for name in sorted(result):
            digest, size = result[name]
            stream.write(f"{digest}\t{size}\t{name}\n")
    print(f"{len(result)} files / {sum(v[1] for v in result.values())} bytes -> "
          f"{archive.stat().st_size} xz bytes in {time.monotonic()-started:.3f}s")
    print(f"Archive SHA256 {archive_hash}")

if __name__ == "__main__":
    main()
