#!/usr/bin/env python3
"""Pocket's downloader: reads one JSON request on stdin, prints one JSON result.

Request:  {"url", "directory", "kind": "Video"|"Pictures", "quality", "ffmpeg", "node"}
Result:   {"path": "..."} on success, {"error": "..."} on failure.

Arguments are always passed as a list (never through a shell), downloads never
overwrite existing files, and no browser cookies or sign-ins are used.
"""
import json
import os
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlparse

SUPPORTED_HOSTS = ("youtube.com", "youtu.be", "twitter.com", "x.com", "instagram.com")
QUALITIES = ("Best", "2160p", "1440p", "1080p", "720p", "480p")
VIDEO_EXTENSIONS = ("mp4", "webm", "mov", "mkv")
TIMEOUT_SECONDS = 1800


def host_of(url):
    return (urlparse(url).hostname or "").lower()


def is_supported(url):
    host = host_of(url)
    return any(host == h or host.endswith("." + h) for h in SUPPORTED_HOSTS)


def is_youtube(url):
    host = host_of(url)
    return host == "youtu.be" or host == "youtube.com" or host.endswith(".youtube.com")


def video_format(quality):
    """yt-dlp format selector: the best stream at or below the chosen height."""
    if quality == "Best":
        return "bv*+ba/b"
    if quality not in QUALITIES:
        raise ValueError("Unknown video quality")
    height = int(quality[:-1])
    return f"bv*[height<={height}]+ba/b[height<={height}]"


def yt_dlp_base(request):
    args = [sys.executable, "-m", "yt_dlp", "--ignore-config", "--no-playlist", "--no-overwrites", "--no-progress"]
    if request.get("node"):
        # YouTube needs a JavaScript runtime to solve its player challenges.
        args += ["--js-runtimes", "node:" + request["node"]]
    if request.get("ffmpeg"):
        args += ["--ffmpeg-location", str(Path(request["ffmpeg"]).parent)]
    return args


def build_command(request):
    """Returns the command to run for a validated request."""
    url, out, kind = request["url"], request["directory"], request.get("kind", "Video")
    if kind == "Video":
        return yt_dlp_base(request) + [
            "-P", out,
            "-o", "%(title).160B [%(id)s] [%(height)sp].%(ext)s",
            "--merge-output-format", "mp4",
            "-f", video_format(request.get("quality", "Best")),
            # Print the final file path so Pocket can point at it.
            "--print", "after_move:filepath",
            "--", url,
        ]
    if kind != "Pictures":
        raise ValueError("Unknown download kind")
    if is_youtube(url):
        return yt_dlp_base(request) + [
            "-P", out,
            "-o", "%(title).160B [%(id)s].%(ext)s",
            "--skip-download", "--write-thumbnail", "--convert-thumbnails", "png",
            "--", url,
        ]
    extensions = ", ".join(repr(e) for e in VIDEO_EXTENSIONS)
    return [
        sys.executable, "-m", "gallery_dl", "--config-ignore", "--no-input",
        "--filter", f"extension not in ({extensions})",
        "-d", out,
        "--", url,
    ]


def downloaded_path(stdout, directory):
    """The last existing file path the tool printed, or the folder if none."""
    for line in reversed(stdout.splitlines()):
        candidate = line.strip().lstrip("# ").strip()
        if candidate and os.path.isfile(candidate):
            return candidate
    return directory


def download(request):
    url = request.get("url", "")
    if not is_supported(url):
        raise ValueError("Paste a YouTube, X, or Instagram link.")
    out = Path(request["directory"])
    out.mkdir(parents=True, exist_ok=True)

    command = [str(part) for part in build_command(request)]
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=TIMEOUT_SECONDS)
    except subprocess.TimeoutExpired:
        raise RuntimeError("The download took longer than 30 minutes and was stopped.")
    if result.returncode:
        raise RuntimeError((result.stderr or result.stdout or "The download failed.")[-3000:])
    return {"path": downloaded_path(result.stdout, str(out))}


def main():
    try:
        print(json.dumps(download(json.load(sys.stdin))))
    except Exception as error:  # Every failure is reported to the app as JSON.
        print(json.dumps({"error": str(error)}))
        sys.exit(1)


if __name__ == "__main__":
    main()
