import contextlib
import io
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from tera_compressor import cli

HAVE_FFMPEG = shutil.which("ffmpeg") and shutil.which("ffprobe")


def make_clip(path: Path, duration: float = 1.0) -> None:
    subprocess.run(
        ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
         "-f", "lavfi", "-i", f"testsrc=size=160x120:rate=10:duration={duration}",
         "-f", "lavfi", "-i", f"sine=frequency=440:duration={duration}",
         "-c:v", "libx264", "-c:a", "aac", str(path)],
        check=True,
    )


class CleanPathTests(unittest.TestCase):
    def test_strips_quotes(self):
        self.assertEqual(cli.clean_path('"/tmp/my video.mp4"'), "/tmp/my video.mp4")
        self.assertEqual(cli.clean_path("'/tmp/a.mp4'"), "/tmp/a.mp4")

    def test_expands_user(self):
        self.assertTrue(cli.clean_path("~/clip.mp4").startswith("/"))


@unittest.skipUnless(HAVE_FFMPEG, "ffmpeg/ffprobe not installed")
class NonInteractiveCliTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.clip = self.dir / "clip.mp4"
        make_clip(self.clip)

    def tearDown(self):
        self.tmp.cleanup()

    def run_cli(self, *argv):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
            try:
                rc = cli.main(list(argv))
            except SystemExit as exc:
                rc = exc.code or 0
        return rc, buf.getvalue()

    def test_level_1(self):
        out_dir = self.dir / "out"
        rc, _ = self.run_cli("-i", str(self.clip), "-o", str(out_dir), "-l", "1", "-y")
        self.assertEqual(rc, 0)
        self.assertTrue((out_dir / "clip_HEVC.mp4").exists())

    def test_custom_level_requires_crf_and_preset(self):
        rc, out = self.run_cli("-i", str(self.clip), "-l", "4", "-y")
        self.assertEqual(rc, 1)
        self.assertIn("custom", out.lower())

    def test_custom_level_with_audio_bitrate(self):
        out_dir = self.dir / "out2"
        rc, _ = self.run_cli("-i", str(self.clip), "-o", str(out_dir), "-l", "4",
                             "--crf", "30", "--preset", "fast",
                             "--audio", "aac", "--audio-bitrate", "96k", "-y")
        self.assertEqual(rc, 0)
        self.assertTrue((out_dir / "clip_HEVC.mp4").exists())

    def test_missing_file(self):
        rc, out = self.run_cli("-i", str(self.dir / "nope.mp4"), "-l", "1", "-y")
        self.assertEqual(rc, 1)
        self.assertIn("not found", out.lower())

    def test_version(self):
        rc, out = self.run_cli("--version")
        self.assertEqual(rc, 0)


if __name__ == "__main__":
    unittest.main()
