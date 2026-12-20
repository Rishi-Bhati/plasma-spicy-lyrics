"""karaoke.py: which streams get moved, and the center engine."""
import sys
import unittest
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1] / "package" / "contents" / "ui" / "tools"
sys.path.insert(0, str(TOOLS))
import karaoke  # noqa: E402


def stream(index, sink, **props):
    return {"index": index, "sink": sink, "properties": props}


class TargetTests(unittest.TestCase):
    def setUp(self):
        self.orig = karaoke.pactl_json

    def tearDown(self):
        karaoke.pactl_json = self.orig

    def fake(self, sinks, streams):
        karaoke.pactl_json = lambda kind: sinks if kind == "sinks" else streams

    def test_movable_stream_is_taken(self):
        self.fake([{"index": 1, "name": "hw", "properties": {}}],
                  [stream(10, 1, **{"application.name": "Spotify"}),
                   stream(11, 1, **{"application.name": "Firefox"})])
        self.assertEqual([s["index"] for s in karaoke.find_targets(["spotify"])], [10])

    def test_pinned_stream_follows_its_filter_output(self):
        # Spotifast: Spotify plays (pinned) into its own filter sink; the filter's output is moved.
        self.fake([{"index": 1, "name": "hw", "properties": {}},
                   {"index": 2, "name": "spotifast.soloist.x", "properties": {"node.link-group": "spotifast.soloist.x"}}],
                  [stream(10, 2, **{"application.name": "Spotify", "node.dont-move": "true"}),
                   stream(11, 1, **{"media.name": "Soloist output", "node.group": "spotifast.soloist.x",
                                    "node.name": "spotifast.soloist.x.output"}),
                   stream(12, 1, **{"application.name": "Firefox"})])
        self.assertEqual([s["index"] for s in karaoke.find_targets(["spotify"])], [11])

    def test_own_playback_is_never_taken(self):
        self.fake([], [stream(10, 1, **{"application.name": karaoke.CLIENT_NAME, "media.name": "spotify"})])
        self.assertEqual(karaoke.find_targets(["spotify"]), [])


class CenterTests(unittest.TestCase):
    def test_removes_what_both_channels_share(self):
        try:
            import numpy as np
        except ImportError:
            self.skipTest("numpy not installed")
        mix = np.array([[0.5, 0.5], [0.7, 0.1]], dtype=np.float32)  # centered, then wide
        out = karaoke.CenterEngine().process(mix)
        self.assertTrue(np.allclose(out[0], 0))
        self.assertTrue(np.allclose(out[1], 0.3))


if __name__ == "__main__":
    unittest.main()
