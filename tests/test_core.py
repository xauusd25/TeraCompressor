import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from tera_compressor import core

HAVE_FFMPEG = shutil.which("ffmpeg") and shutil.which("ffprobe")


def make_clip(path: Path, duration: float = 1.0) -> None:
    subprocess.run(
        ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
         "-f", "lavfi", "-i", f"testsrc=size=160x120:rate=10:duration={duration}",
         "-f", "lavfi", "-i", f"sine=frequency=440:duration={duration}",
         "-c:v", "libx264", "-c:a", "aac", str(path)],
        check=True,
    )


class PureLogicTests(unittest.TestCase):
    def test_levels_match_spec(self):
        self.assertEqual((core.LEVELS["1"].crf, core.LEVELS["1"].preset), (28, "medium"))
        self.assertEqual((core.LEVELS["2"].crf, core.LEVELS["2"].preset), (22, "fast"))
        self.assertEqual((core.LEVELS["3"].crf, core.LEVELS["3"].preset), (33, "slow"))

    def test_validate_crf(self):
        self.assertEqual(core.validate_crf("28"), 28)
        with self.assertRaises(ValueError):
            core.validate_crf("abc")
        with self.assertRaises(ValueError):
            core.validate_crf("99")

    def test_validate_preset(self):
        self.assertEqual(core.validate_preset("Fast"), "fast")
        with self.assertRaises(ValueError):
            core.validate_preset("turbo")

    def test_custom_level_copy_skips_bitrate(self):
        lvl = core.custom_level(24, "fast", "copy", None)
        self.assertEqual(lvl.audio_codec, "copy")
        self.assertIsNone(lvl.audio_bitrate)

    def test_custom_level_named_codec_keeps_bitrate(self):
        lvl = core.custom_level(24, "fast", "aac", "192k")
        self.assertEqual((lvl.audio_codec, lvl.audio_bitrate), ("aac", "192k"))

    def test_build_command_recommended(self):
        cmd = core.build_command("ffmpeg", Path("in.mp4"), Path("out.mp4"), core.LEVELS["1"])
        self.assertEqual(cmd, [
            "ffmpeg", "-n", "-i", "in.mp4",
            "-c:v", "libx265", "-crf", "28", "-preset", "medium", "-tag:v", "hvc1",
            "-c:a", "aac", "-b:a", "128k", "out.mp4",
        ])

    def test_build_command_copy_audio_has_no_bitrate_flag(self):
        lvl = core.custom_level(30, "fast", "copy", None)
        cmd = core.build_command("ffmpeg", Path("in.mp4"), Path("out.mp4"), lvl)
        self.assertIn("-c:a", cmd)
        self.assertIn("copy", cmd)
        self.assertNotIn("-b:a", cmd)

    def test_movie_mode_keeps_all_tracks(self):
        lvl = core.Level("1", "Recommended", 28, "medium", "copy", None, movie=True)
        cmd = core.build_command("ffmpeg", Path("in.mkv"), Path("out.mkv"), lvl)
        self.assertIn("-map", cmd)
        self.assertNotIn("-c:a", cmd)

    def test_resolve_output_path_avoids_collision(self):
        with tempfile.TemporaryDirectory() as d:
            out_dir = Path(d)
            p1 = core.resolve_output_path(Path("clip.mp4"), out_dir)
            p1.touch()
            p2 = core.resolve_output_path(Path("clip.mp4"), out_dir)
            self.assertNotEqual(p1, p2)
            self.assertTrue(p2.name.startswith("clip_HEVC"))

    def test_find_tool_missing_raises(self):
        with self.assertRaises(core.ToolNotFound):
            core.find_tool("definitely-not-a-real-binary-xyz", "TERA_NOPE")


@unittest.skipUnless(HAVE_FFMPEG, "ffmpeg/ffprobe not installed")
class EncodeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.clip = self.dir / "clip.mp4"
        make_clip(self.clip)

    def tearDown(self):
        self.tmp.cleanup()

    def test_probe_duration(self):
        d = core.probe_duration("ffprobe", self.clip)
        self.assertIsNotNone(d)
        self.assertAlmostEqual(d, 1.0, delta=0.3)

    def test_encode_produces_hevc(self):
        out = self.dir / "out.mp4"
        result = core.encode("ffmpeg", self.clip, out, core.LEVELS["1"])
        self.assertTrue(out.exists())
        self.assertEqual(result.output_path, out)
        self.assertGreater(result.output_size, 0)

        probe = subprocess.run(
            ["ffprobe", "-v", "error", "-select_streams", "v:0",
             "-show_entries", "stream=codec_name", "-of", "csv=p=0", str(out)],
            capture_output=True, text=True, check=True,
        )
        self.assertEqual(probe.stdout.strip(), "hevc")

    def test_encode_copy_audio(self):
        out = self.dir / "out_copy.mp4"
        lvl = core.custom_level(32, "fast", "copy", None)
        core.encode("ffmpeg", self.clip, out, lvl)
        self.assertTrue(out.exists())

    def test_encode_bad_input_raises(self):
        with self.assertRaises(Exception):
            core.encode("ffmpeg", self.dir / "nope.mp4", self.dir / "out2.mp4", core.LEVELS["1"])

    def test_progress_callback_fires(self):
        out = self.dir / "out_progress.mp4"
        seen = []
        core.encode("ffmpeg", self.clip, out, core.LEVELS["2"],
                    duration=core.probe_duration("ffprobe", self.clip),
                    on_progress=lambda frac, line: seen.append(frac))
        self.assertTrue(len(seen) > 0)


if __name__ == "__main__":
    unittest.main()
