#!/usr/bin/env python3
"""Pocket's downloader: reads one JSON request on stdin, prints one JSON result.

Request:  {"url", "directory", "kind": "Video"|"Pictures", "quality", "ffmpeg", "node"}
Result:   {"path": "..."} on success, {"error": "..."} on failure.
Progress: while downloading, lines on stderr of the form `POCKET {"title": ..., "fraction": 0.38}`.
          `fraction` is null when the size isn't known (pictures, or a site that doesn't say).

Arguments are always passed as a list (never through a shell), downloads never
overwrite existing files, and no browser cookies or sign-ins are used.
"""
import json
import os
import re
import signal
import subprocess
import sys
import threading
import time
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
    args = [sys.executable, "-m", "yt_dlp", "--ignore-config", "--no-playlist", "--no-overwrites", "--no-update"]
    if request.get("node"):
        # YouTube needs a JavaScript runtime to solve its player challenges.
        args += ["--js-runtimes", "node:" + request["node"]]
    if request.get("ffmpeg"):
        args += ["--ffmpeg-location", str(Path(request["ffmpeg"]).parent)]
    return args


INFO_MARK = "POCKET-INFO"
PROGRESS_MARK = "POCKET-PROGRESS"
# A merged download fetches video and audio separately: their sizes add up to the whole.
SIZES = ("%(requested_formats.0.filesize,requested_formats.0.filesize_approx)s|"
         "%(requested_formats.1.filesize,requested_formats.1.filesize_approx)s|"
         "%(filesize,filesize_approx)s")
PROGRESS = "%(info.format_id)s|%(progress.downloaded_bytes)s|%(progress.total_bytes,progress.total_bytes_estimate)s"


def number(text):
    try:
        value = float(text)
    except (TypeError, ValueError):
        return None
    return value if value > 0 else None


class Progress:
    """Turns yt-dlp's marked output lines into an overall fraction across all the streams of a download."""

    def __init__(self):
        self.title = None
        self.video_id = None
        self.total = None
        self.streams = {}

    def feed(self, line):
        """Returns True when the line was one of ours (and so isn't part of the tool's real output)."""
        if line.startswith(INFO_MARK + " "):
            parts = line[len(INFO_MARK) + 1:].split("|")
            if len(parts) >= 5:
                # The title may itself contain "|": the id is first, the three sizes last.
                self.video_id, self.title = parts[0], "|".join(parts[1:-3])
                first, second, whole = (number(part) for part in parts[-3:])
                self.total = first + second if first and second else whole
            return True
        if line.startswith(PROGRESS_MARK + " "):
            parts = line[len(PROGRESS_MARK) + 1:].split("|")
            if len(parts) == 3:
                stream, done, size = parts[0], number(parts[1]) or 0, number(parts[2])
                self.streams[stream] = (done, size)
            return True
        return False

    @property
    def fraction(self):
        done = sum(done for done, _ in self.streams.values())
        total = self.total
        if total is None and len(self.streams) == 1:
            # Nothing announced: a single stream that knows its own size is still a true fraction.
            total = next(iter(self.streams.values()))[1]
        if not total:
            return None
        return max(0.0, min(1.0, done / total))

    def report(self):
        sys.stderr.write("POCKET " + json.dumps({"title": self.title, "fraction": self.fraction}) + "\n")
        sys.stderr.flush()


def build_command(request):
    """Returns the command to run for a validated request."""
    url, out, kind = request["url"], request["directory"], request.get("kind", "Video")
    if kind == "Video":
        return yt_dlp_base(request) + [
            "-P", out,
            "-o", "%(title).160B [%(id)s] [%(height)sp].%(ext)s",
            "--merge-output-format", "mp4",
            "-f", video_format(request.get("quality", "Best")),
            # The title, id and expected sizes before downloading, then progress, for the progress ring.
            "--print", "before_dl:" + INFO_MARK + " %(id)s|%(title)s|" + SIZES,
            "--progress", "--newline", "--progress-template", "download:" + PROGRESS_MARK + " " + PROGRESS,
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


def remove_partial_files(directory, video_id, started):
    """After a cancelled download: the unfinished pieces yt-dlp left behind for this video, nothing else."""
    if not video_id:
        return
    for path in Path(directory).iterdir():
        name = path.name
        unfinished = name.endswith((".part", ".ytdl", ".temp")) or re.search(r"\.f[0-9a-z-]+\.\w+$", name)
        if f"[{video_id}]" in name and unfinished and path.is_file() and path.stat().st_mtime >= started - 1:
            path.unlink(missing_ok=True)


def run(command, progress, cancelled):
    """Runs the tool, reporting progress as it goes. Returns (status, stdout, stderr)."""
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
    stderr = []
    reader = threading.Thread(target=lambda: stderr.extend(process.stderr), daemon=True)
    reader.start()
    timer = threading.Timer(TIMEOUT_SECONDS, process.kill)
    timer.start()
    stop = lambda *_: (cancelled.set(), process.terminate())
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    output = []
    try:
        for line in process.stdout:
            if progress.feed(line.rstrip("\n")):
                progress.report()
            else:
                output.append(line)
        process.wait()
    finally:
        timer.cancel()
    reader.join(timeout=5)
    return process.returncode, "".join(output), "".join(stderr)


def download(request):
    url = request.get("url", "")
    if not is_supported(url):
        raise ValueError("Paste a YouTube, X, or Instagram link.")
    out = Path(request["directory"])
    out.mkdir(parents=True, exist_ok=True)

    command = [str(part) for part in build_command(request)]
    progress, cancelled, started = Progress(), threading.Event(), time.time()
    status, stdout, stderr = run(command, progress, cancelled)
    if cancelled.is_set():
        remove_partial_files(out, progress.video_id, started)
        raise RuntimeError("Cancelled")
    if status == -signal.SIGKILL:
        raise RuntimeError("The download took longer than 30 minutes and was stopped.")
    if status:
        raise RuntimeError((stderr or stdout or "The download failed.")[-3000:])
    return {"path": downloaded_path(stdout, str(out))}


def main():
    try:
        print(json.dumps(download(json.load(sys.stdin))))
    except Exception as error:  # Every failure is reported to the app as JSON.
        print(json.dumps({"error": str(error)}))
        sys.exit(1)


if __name__ == "__main__":
    main()
