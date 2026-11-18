"""Tests for Resources/download.py. Run with: python3 -m unittest discover -s Tests"""
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Resources"))
import download  # noqa: E402


def request(**overrides):
    base = {"url": "https://www.youtube.com/watch?v=abc", "directory": "/tmp/out", "kind": "Video",
            "quality": "Best", "ffmpeg": "/opt/homebrew/bin/ffmpeg", "node": "/usr/local/bin/node"}
    base.update(overrides)
    return base


class DownloadTests(unittest.TestCase):
    def test_video_format_caps_height(self):
        self.assertEqual(download.video_format("Best"), "bv*+ba/b")
        self.assertEqual(download.video_format("720p"), "bv*[height<=720]+ba/b[height<=720]")
        with self.assertRaises(ValueError):
            download.video_format("9000p")

    def test_supported_hosts(self):
        for url in ["https://youtu.be/x", "https://m.youtube.com/watch?v=x", "https://x.com/a/status/1",
                    "https://www.instagram.com/p/abc/"]:
            self.assertTrue(download.is_supported(url), url)
        for url in ["https://notyoutube.com/x", "https://youtube.com.evil.example/", "file:///etc/passwd"]:
            self.assertFalse(download.is_supported(url), url)

    def test_video_command(self):
        command = download.build_command(request(quality="1080p"))
        self.assertIn("yt_dlp", command)
        self.assertIn("node:/usr/local/bin/node", command)
        self.assertEqual(command[command.index("--ffmpeg-location") + 1], "/opt/homebrew/bin")
        self.assertIn("bv*[height<=1080]+ba/b[height<=1080]", command)
        self.assertIn("after_move:filepath", command)
        self.assertEqual(command[-2:], ["--", "https://www.youtube.com/watch?v=abc"])

    def test_tools_are_optional(self):
        command = download.build_command(request(node=None, ffmpeg=None))
        self.assertNotIn("--js-runtimes", command)
        self.assertNotIn("--ffmpeg-location", command)

    def test_youtube_pictures_saves_the_thumbnail(self):
        command = download.build_command(request(kind="Pictures"))
        self.assertIn("--skip-download", command)
        self.assertIn("--write-thumbnail", command)

    def test_social_pictures_use_gallery_dl_without_videos(self):
        command = download.build_command(request(kind="Pictures", url="https://x.com/a/status/1"))
        self.assertIn("gallery_dl", command)
        self.assertIn("extension not in ('mp4', 'webm', 'mov', 'mkv')", command)

    def test_no_cookies_or_shell(self):
        for kind, url in [("Video", "https://youtu.be/x"), ("Pictures", "https://youtu.be/x"), ("Pictures", "https://x.com/a")]:
            command = download.build_command(request(kind=kind, url=url))
            self.assertFalse(any("cookies" in part for part in command))

    def test_unknown_kind_rejected(self):
        with self.assertRaises(ValueError):
            download.build_command(request(kind="Audio"))

    def test_unsupported_link_rejected_before_running_anything(self):
        with self.assertRaises(ValueError):
            download.download(request(url="https://example.com/video"))

    def test_downloaded_path_picks_last_existing_file(self):
        with tempfile.TemporaryDirectory() as folder:
            first, second = Path(folder) / "a.mp4", Path(folder) / "b.jpg"
            first.write_text("x")
            second.write_text("y")
            stdout = f"{first}\nsome log line\n# {second}\n"
            self.assertEqual(download.downloaded_path(stdout, folder), str(second))
            self.assertEqual(download.downloaded_path("nothing useful", folder), folder)


if __name__ == "__main__":
    unittest.main()
