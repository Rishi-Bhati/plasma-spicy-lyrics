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


class RoutingAndCleanupTests(unittest.TestCase):
    def setUp(self):
        self.orig = {
            "pactl": karaoke.pactl,
            "pactl_json": karaoke.pactl_json,
            "default_sink": karaoke.default_sink,
            "our_modules": karaoke.our_modules,
            "unpin": karaoke.unpin,
            "save_state": karaoke.save_state,
            "STATE_FILE": karaoke.STATE_FILE,
        }
        self.calls = []
        karaoke.save_state = lambda state: self.calls.append(("save_state", dict(state)))
        karaoke.STATE_FILE = "/tmp/nonexistent-spicy-lyrics-test-state.json"

    def tearDown(self):
        for k, v in self.orig.items():
            setattr(karaoke, k, v)

    def _wire(self, sinks, streams, default="jbl_speaker", modules=("99",)):
        karaoke.pactl_json = lambda kind: sinks if kind == "sinks" else streams
        karaoke.default_sink = lambda: default
        karaoke.our_modules = lambda: list(modules)
        karaoke.pactl = lambda *a, **kw: (self.calls.append(("pactl", a)), "")[1]
        karaoke.unpin = lambda node: self.calls.append(("unpin", str(node)))

    def test_cleanup_moves_to_current_default_before_unloading_when_follow_true(self):
        sinks = [
            {"index": 1, "name": "laptop_speakers", "properties": {}},
            {"index": 2, "name": "jbl_speaker", "properties": {}},
            {"index": 3, "name": karaoke.SINK_NAME, "properties": {}},
        ]
        streams = [
            stream(10, 3, **{"object.id": "42", "application.name": "Spotify"}),
            stream(11, 3, **{"object.id": "43", "application.name": karaoke.CLIENT_NAME}),
        ]
        self._wire(sinks, streams, default="jbl_speaker", modules=("99",))

        # Even if state["output"] still names laptop_speakers, follow=True must restore to JBL.
        karaoke.cleanup({"output": "laptop_speakers", "follow": True, "moved": ["42"]})

        actions = [(tag, args[0] if tag == "pactl" else args) for tag, args in self.calls]
        self.assertEqual(self.calls[0], ("pactl", ("move-sink-input", "10", "jbl_speaker")))
        self.assertIn(("unpin", "42"), self.calls)
        self.assertIn(("pactl", ("unload-module", "99")), self.calls)
        # Move and unpin must both happen BEFORE unloading the null sink.
        move_i = actions.index(("pactl", "move-sink-input"))
        unpin_i = actions.index(("unpin", "42"))
        unload_i = actions.index(("pactl", "unload-module"))
        self.assertLess(move_i, unload_i)
        self.assertLess(unpin_i, unload_i)
        # Never move our own playback stream.
        self.assertFalse(any(t == "pactl" and len(a) > 1 and a[1] == "11" for t, a in self.calls))

    def test_cleanup_keeps_explicit_pin_when_follow_false(self):
        sinks = [
            {"index": 1, "name": "usb_dac", "properties": {}},
            {"index": 2, "name": "jbl_speaker", "properties": {}},
            {"index": 3, "name": karaoke.SINK_NAME, "properties": {}},
        ]
        streams = [stream(10, 3, **{"object.id": "42", "application.name": "Spotify"})]
        self._wire(sinks, streams, default="jbl_speaker", modules=("99",))

        karaoke.cleanup({"output": "usb_dac", "follow": False, "moved": ["42"]})

        self.assertEqual(self.calls[0], ("pactl", ("move-sink-input", "10", "usb_dac")))
        self.assertFalse(any(t == "unpin" for t, _ in self.calls))
        self.assertEqual(self.calls[-1], ("pactl", ("unload-module", "99")))

    def test_cleanup_falls_back_to_default_and_unpins_if_pinned_sink_vanished(self):
        sinks = [
            {"index": 2, "name": "jbl_speaker", "properties": {}},
            {"index": 3, "name": karaoke.SINK_NAME, "properties": {}},
        ]
        streams = [stream(10, 3, **{"object.id": "42", "application.name": "Spotify"})]
        self._wire(sinks, streams, default="jbl_speaker", modules=("99",))

        karaoke.cleanup({"output": "unplugged_usb_dac", "follow": False, "moved": ["42"]})

        self.assertEqual(self.calls[0], ("pactl", ("move-sink-input", "10", "jbl_speaker")))
        self.assertIn(("unpin", "42"), self.calls)

    def test_cleanup_restores_saved_volumes_after_crash(self):
        sinks = [{"index": 2, "name": "jbl_speaker", "properties": {}},
                 {"index": 3, "name": karaoke.SINK_NAME, "properties": {}}]
        self._wire(sinks, [], default="jbl_speaker", modules=("99",))

        karaoke.cleanup({"output": "jbl_speaker", "follow": True, "moved": [],
                         "volumes": {"10": [52000, 52000]}})

        self.assertIn(("pactl", ("set-sink-input-volume", "10", "52000", "52000")), self.calls)

    def test_restore_streams_zeroes_moves_unpins_and_ramps_to_exact_volume(self):
        sinks = [
            {"index": 2, "name": "jbl_speaker", "properties": {}},
            {"index": 3, "name": karaoke.SINK_NAME, "properties": {}},
        ]
        s = stream(10, 3, **{"object.id": "42", "application.name": "Spotify"})
        s["mute"] = False
        s["volume"] = {
            "front-left": {"value": 60000, "value_percent": "92%"},
            "front-right": {"value": 60000, "value_percent": "92%"},
        }
        self._wire(sinks, [s], default="jbl_speaker")

        router = karaoke.Router(["spotify"])
        router.output = "laptop_speakers"
        router.follow = True
        router.moved = ["42"]
        router.restore_streams(fade_ms=5, steps=3)

        pactl_calls = [a for t, a in self.calls if t == "pactl"]
        # First set volume to 0, then move to current default, then ramp up to exact 60000.
        self.assertEqual(pactl_calls[0], ("set-sink-input-volume", "10", "0", "0"))
        self.assertEqual(pactl_calls[1], ("move-sink-input", "10", "jbl_speaker"))
        self.assertIn(("unpin", "42"), self.calls)
        vol_steps = [int(a[2]) for a in pactl_calls if a[0] == "set-sink-input-volume"]
        self.assertEqual(vol_steps[0], 0)
        self.assertEqual(vol_steps[-1], 60000)
        self.assertEqual(vol_steps, sorted(vol_steps))
        self.assertEqual(router.volumes, {})

    def test_restore_streams_does_not_touch_muted_stream_volume(self):
        sinks = [
            {"index": 2, "name": "jbl_speaker", "properties": {}},
            {"index": 3, "name": karaoke.SINK_NAME, "properties": {}},
        ]
        s = stream(10, 3, **{"object.id": "42", "application.name": "Spotify"})
        s["mute"] = True
        s["volume"] = {"front-left": {"value": 65536}, "front-right": {"value": 65536}}
        self._wire(sinks, [s], default="jbl_speaker")

        router = karaoke.Router(["spotify"])
        router.follow = True
        router.restore_streams(fade_ms=5, steps=2)

        pactl_calls = [a for t, a in self.calls if t == "pactl"]
        self.assertEqual(pactl_calls, [("move-sink-input", "10", "jbl_speaker")])


class TransitionMixerTests(unittest.TestCase):
    def setUp(self):
        try:
            import numpy as np
        except ImportError:
            self.skipTest("numpy not installed")
        self.np = np

    def _const(self, frames, value):
        return self.np.full((frames, karaoke.CHANNELS), value, dtype=self.np.float32).tobytes()

    def _arr(self, data):
        return self.np.frombuffer(data, dtype=self.np.float32).reshape(-1, karaoke.CHANNELS)

    def test_priming_plays_dry_skips_lookahead_and_dips_without_overlap(self):
        np = self.np
        m = karaoke.TransitionMixer(chunk=64, target=128, lookahead=32, np_mod=np,
                                    dip_out=128, dip_in=128, xfade_out=128, ramp_in=16, drain_chunks=2)
        # While priming, dry audio plays immediately with a short ramp-in on the first chunk.
        m.push_dry(self._const(64, 1.0))
        out, ready, level = m.next_chunk()
        self.assertFalse(ready)
        self.assertIsNone(level)
        self.assertEqual(m.mode, "priming")
        arr = self._arr(out)
        self.assertAlmostEqual(float(arr[0, 0]), 0.0, places=4)
        self.assertAlmostEqual(float(arr[-1, 0]), 1.0, places=4)

        # Wet audio: 32 leading lookahead zeros (should be skipped) + 128 frames of value 2.0.
        m.push_wet(self._const(32, 0.0) + self._const(128, 2.0))
        self.assertEqual(m.wet_frames, 128)
        m.push_dry(self._const(128, 1.0))

        # Next 2 chunks hit target -> dip_out: dry fades smoothly from 1.0 to ~0.0 with ZERO wet overlap.
        out1, ready1, level1 = m.next_chunk()
        self.assertFalse(ready1)
        self.assertIsNone(level1)
        self.assertEqual(m.mode, "dip_out")
        self.assertEqual(m.wet_frames, 128)  # wet untouched during dip_out
        a1 = self._arr(out1)
        self.assertAlmostEqual(float(a1[0, 0]), 1.0, places=3)
        self.assertLess(float(a1[-1, 0]), float(a1[0, 0]))

        out2, ready2, level2 = m.next_chunk()
        self.assertFalse(ready2)
        self.assertIsNone(level2)
        self.assertEqual(m.mode, "dip_in")
        self.assertEqual(len(m.dry_fifo), 0)
        self.assertEqual(m.wet_frames, 128)  # still untouched until dip_in
        a2 = self._arr(out2)
        self.assertLess(float(a2[-1, 0]), 0.05)

        # Next 2 chunks are dip_in: becomes ready on first wet chunk and ramps wet (2.0) from 0 -> 2.0.
        out3, ready3, level3 = m.next_chunk()
        self.assertTrue(ready3)
        self.assertEqual(level3, 128)
        self.assertEqual(m.mode, "dip_in")
        a3 = self._arr(out3)
        self.assertAlmostEqual(float(a3[0, 0]), 0.0, places=4)
        self.assertGreater(float(a3[-1, 0]), 1.0)

        out4, ready4, _ = m.next_chunk()
        self.assertFalse(ready4)
        self.assertEqual(m.mode, "running")
        a4 = self._arr(out4)
        self.assertAlmostEqual(float(a4[-1, 0]), 2.0, delta=0.05)

    def test_dip_skips_dip_out_when_dry_never_started(self):
        np = self.np
        m = karaoke.TransitionMixer(chunk=64, target=64, lookahead=0, np_mod=np,
                                    dip_out=128, dip_in=64, ramp_in=16)
        m.push_wet(self._const(64, 2.0))
        out, ready, level = m.next_chunk()
        self.assertTrue(ready)
        self.assertEqual(level, 64)
        self.assertEqual(m.mode, "running")
        arr = self._arr(out)
        self.assertAlmostEqual(float(arr[0, 0]), 0.0, places=4)
        self.assertAlmostEqual(float(arr[-1, 0]), 2.0, delta=0.05)

    def test_fade_out_before_ready_fades_dry_not_wet(self):
        np = self.np
        m = karaoke.TransitionMixer(chunk=64, target=128, lookahead=0, np_mod=np,
                                    dip_out=64, dip_in=64, xfade_out=64, drain_chunks=1)
        m.push_dry(self._const(128, 1.0))
        m.push_wet(self._const(64, 5.0))  # below target, wet has not started playing
        m.next_chunk()  # priming plays dry
        m.begin_fade_out()
        a = self._arr(m.next_chunk()[0])
        # Must fade from dry (1.0), never jump to wet (5.0).
        self.assertAlmostEqual(float(a[0, 0]), 1.0, places=3)
        self.assertLess(float(a[-1, 0]), 0.1)

    def test_running_underrun_reprimes_with_silence_and_ramps_back_in(self):
        np = self.np
        m = karaoke.TransitionMixer(chunk=64, target=128, lookahead=0, np_mod=np,
                                    dip_out=64, dip_in=64, ramp_in=16)
        m.push_wet(self._const(128, 1.0))
        m.next_chunk()  # dip_in -> running (dry never started)
        self.assertEqual(m.mode, "running")
        m.next_chunk()  # consumes remaining 64 wet frames

        # Next chunk underruns (pause/seek): increments dry_count, outputs silence.
        out, _, level = m.next_chunk()
        self.assertEqual(m.dry_count, 1)
        self.assertTrue(m.buffering)
        self.assertIsNone(level)
        self.assertTrue(np.allclose(self._arr(out), 0.0))

        # Below target: stays silent.
        m.push_wet(self._const(64, 1.0))
        out, _, _ = m.next_chunk()
        self.assertTrue(m.buffering)
        self.assertTrue(np.allclose(self._arr(out), 0.0))

        # Reaches target: resumes with micro-ramp-in from 0 to 1.
        m.push_wet(self._const(64, 1.0))
        out, _, level = m.next_chunk()
        self.assertFalse(m.buffering)
        self.assertEqual(level, 128)
        arr = self._arr(out)
        self.assertAlmostEqual(float(arr[0, 0]), 0.0, places=4)
        self.assertAlmostEqual(float(arr[-1, 0]), 1.0, places=4)

    def test_fade_out_ramps_to_zero_and_drains_before_done(self):
        np = self.np
        m = karaoke.TransitionMixer(chunk=64, target=64, lookahead=0, np_mod=np,
                                    dip_out=64, dip_in=64, xfade_out=128, drain_chunks=2)
        m.push_wet(self._const(256, 1.0))
        m.next_chunk()  # dip_in -> running
        m.begin_fade_out()
        self.assertEqual(m.mode, "fading_out")

        a1 = self._arr(m.next_chunk()[0])
        a2 = self._arr(m.next_chunk()[0])
        self.assertAlmostEqual(float(a1[0, 0]), 1.0, places=3)
        self.assertLess(float(a1[-1, 0]), float(a1[0, 0]))
        self.assertLess(float(a2[-1, 0]), 0.05)

        # Two silent drain chunks, then done (empty bytes).
        for _ in range(2):
            d, _, _ = m.next_chunk()
            self.assertEqual(len(d), 64 * karaoke.FRAME_BYTES)
            self.assertTrue(np.allclose(self._arr(d), 0.0))
        d, _, _ = m.next_chunk()
        self.assertEqual(d, b"")
        self.assertEqual(m.mode, "done")

    def test_stem_block_full_mix_is_bit_exact_and_gain_ramps_smoothly(self):
        np = self.np
        sources = ("vocals", "drums", "bass", "other")
        vocals = np.full((128, 2), 0.5, dtype=np.float32)
        drums = np.full((128, 2), 0.25, dtype=np.float32)
        bass = np.full((128, 2), 0.125, dtype=np.float32)
        other = np.full((128, 2), 0.0625, dtype=np.float32)
        part = vocals + drums + bass + other
        # Slightly perturb part so bit-exact pass-through differs from summed stems.
        part = part + np.float32(1e-6)
        stems = {"vocals": vocals, "drums": drums, "bass": bass, "other": other}
        levels = [{"vocals": 0.5, "drums": 0.25, "bass": 0.125, "other": 0.0625},
                  {"vocals": 0.4, "drums": 0.3, "bass": 0.1, "other": 0.05}]
        all_one = {s: 1.0 for s in sources}
        m = karaoke.TransitionMixer(chunk=64, target=64, lookahead=0, np_mod=np,
                                    dip_out=0, dip_in=0, ramp_in=0,
                                    sources=sources, initial_gains=all_one)
        m.push_wet_block(karaoke.StemBlock(part, stems, levels, subblock=64))

        # All gains 1.0 -> bit-exact pass-through of part + exact first sub-block env.
        out1, ready1, _ = m.next_chunk(all_one)
        self.assertTrue(ready1)
        self.assertEqual(m.last_env, levels[0])
        self.assertTrue(np.array_equal(self._arr(out1), part[:64]))

        # Change vocals gain 1.0 -> 0.0 across next chunk -> smooth linear ramp.
        karaoke_gains = dict(all_one, vocals=0.0)
        out2, _, _ = m.next_chunk(karaoke_gains)
        self.assertEqual(m.last_env, levels[1])
        a2 = self._arr(out2)
        self.assertAlmostEqual(float(a2[0, 0]), float(part[64, 0] - 0.5 / 64.0), places=5)
        self.assertAlmostEqual(float(a2[-1, 0]), float(part[127, 0] - 0.5), places=5)
        self.assertGreater(float(a2[0, 0]), float(a2[-1, 0]))

    def test_stem_block_lookahead_skip_and_boundary_crossing_env(self):
        np = self.np
        sources = ("vocals", "drums")
        part1 = np.full((100, 2), 1.0, dtype=np.float32)
        stems1 = {"vocals": np.full((100, 2), 0.2, dtype=np.float32),
                  "drums": np.full((100, 2), 0.8, dtype=np.float32)}
        levels1 = [{"vocals": 0.2, "drums": 0.8}, {"vocals": 0.4, "drums": 0.6}]  # subblock=64
        part2 = np.full((100, 2), 2.0, dtype=np.float32)
        stems2 = {"vocals": np.full((100, 2), 0.5, dtype=np.float32),
                  "drums": np.full((100, 2), 1.5, dtype=np.float32)}
        levels2 = [{"vocals": 0.6, "drums": 0.4}, {"vocals": 0.8, "drums": 0.2}]

        ring = karaoke.StemRing(sources=sources, max_frames=200, np_mod=np)
        ring.push(part1, stems1, levels1, subblock=64, skip=64)  # leaves 36 frames of levels1[1]
        ring.push(part2, stems2, levels2, subblock=64, skip=0)   # 100 frames
        self.assertEqual(ring.total_frames, 136)

        p, s, env = ring.pop_chunk(64)
        self.assertEqual(p.shape, (64, 2))
        self.assertAlmostEqual(float(p[0, 0]), 1.0, places=5)
        self.assertAlmostEqual(float(p[36, 0]), 2.0, places=5)
        self.assertAlmostEqual(float(s["drums"][0, 0]), 0.8, places=5)
        self.assertAlmostEqual(float(s["drums"][36, 0]), 1.5, places=5)
        expected_voc = (36 * 0.4**2 + 28 * 0.6**2) / 64.0
        self.assertAlmostEqual(env["vocals"], expected_voc ** 0.5, places=4)

    def test_stem_ring_bounds_memory_by_dropping_oldest(self):
        np = self.np
        ring = karaoke.StemRing(sources=("vocals",), max_frames=128, np_mod=np)
        for i in range(4):
            p = np.full((64, 2), float(i + 1), dtype=np.float32)
            ring.push(p, {"vocals": p.copy()})
        self.assertEqual(ring.total_frames, 128)
        self.assertEqual(ring.dropped_frames, 128)
        p, _, _ = ring.pop_chunk(64)
        self.assertAlmostEqual(float(p[0, 0]), 3.0, places=5)

    def test_stem_block_silence_plays_part_without_stems(self):
        np = self.np
        part = np.full((64, 2), 0.0, dtype=np.float32)
        levels = [{"vocals": 0.0, "drums": 0.0}]
        m = karaoke.TransitionMixer(chunk=64, target=64, lookahead=0, np_mod=np,
                                    dip_out=0, dip_in=0, ramp_in=0,
                                    sources=("vocals", "drums"))
        m.push_wet_block(karaoke.StemBlock(part, None, levels, subblock=64))
        out, ready, _ = m.next_chunk({"vocals": 0.0, "drums": 1.0})
        self.assertTrue(ready)
        self.assertEqual(m.last_env, levels[0])
        self.assertTrue(np.allclose(self._arr(out), 0.0))


class PitchTests(unittest.TestCase):
    def setUp(self):
        try:
            import numpy as np
        except ImportError:
            self.skipTest("numpy not installed")
        self.np = np

    def _sine(self, freq, frames, rate=karaoke.RATE, amp=0.5):
        t = self.np.arange(frames, dtype=self.np.float32) / float(rate)
        return (amp * self.np.sin(2.0 * self.np.pi * freq * t)).astype(self.np.float32)

    def test_220hz_sine_high_confidence_and_accurate(self):
        sig = self._sine(220.0, 4096)
        freq, conf = karaoke.estimate_pitch(sig, karaoke.RATE)
        self.assertGreater(conf, 0.9)
        self.assertAlmostEqual(freq, 220.0, delta=2.0)

    def test_440hz_and_110hz_sines(self):
        for target in (110.0, 440.0, 659.25):
            sig = self._sine(target, 4096)
            freq, conf = karaoke.estimate_pitch(sig, karaoke.RATE)
            self.assertGreater(conf, 0.9, msg=f"low conf for {target} Hz")
            self.assertAlmostEqual(freq, target, delta=target * 0.015, msg=f"wrong freq for {target} Hz")

    def test_silence_returns_zero_confidence(self):
        sig = self.np.zeros(4096, dtype=self.np.float32)
        freq, conf = karaoke.estimate_pitch(sig, karaoke.RATE)
        self.assertEqual(freq, 0.0)
        self.assertEqual(conf, 0.0)

    def test_noise_has_low_confidence(self):
        rng = self.np.random.default_rng(42)
        sig = (rng.standard_normal(4096) * 0.2).astype(self.np.float32)
        _, conf = karaoke.estimate_pitch(sig, karaoke.RATE)
        self.assertLess(conf, 0.5)

    def test_short_input_returns_zero_confidence(self):
        freq, conf = karaoke.estimate_pitch(self.np.ones(8, dtype=self.np.float32), karaoke.RATE)
        self.assertEqual(freq, 0.0)
        self.assertEqual(conf, 0.0)

    def test_extract_pitch_frames_skips_silence_and_tracks_20ms_hops(self):
        import time
        block = int(karaoke.RATE * 0.25)
        silent = self.np.zeros(block, dtype=self.np.float32)
        frames, tail = karaoke.extract_pitch_frames(silent, karaoke.RATE)
        self.assertEqual(frames, [])

        sig = self._sine(220.0, block, amp=0.3)
        t0 = time.monotonic()
        frames, tail = karaoke.extract_pitch_frames(sig, karaoke.RATE, prev_tail=tail)
        elapsed_ms = (time.monotonic() - t0) * 1000.0
        self.assertGreaterEqual(len(frames), 10)
        self.assertLess(elapsed_ms, 100.0)  # generous CI ceiling; typical is <3 ms
        # MIDI 57 = A3 (220 Hz). Skip the very first frame (half-padded with previous silence).
        for offset_ms, midi, conf, rms in frames[1:]:
            self.assertGreaterEqual(offset_ms, 0.0)
            self.assertLess(offset_ms, 250.0)
            self.assertAlmostEqual(midi, 57.0, delta=0.25)
            self.assertGreater(conf, 0.9)
            self.assertGreater(rms, karaoke.PITCH_RMS_THRESHOLD)


class FallbackFlagTests(unittest.TestCase):
    def test_cli_accepts_fallback_flag_with_check(self):
        import json
        import subprocess
        r = subprocess.run(
            [sys.executable, str(TOOLS / "karaoke.py"), "--check", "--fallback"],
            capture_output=True, text=True, timeout=10, check=True,
        )
        info = json.loads(r.stdout)
        self.assertTrue(info["center"])
        self.assertIn("demucs", info)
        self.assertIn("cuda", info)


class WarmupTests(unittest.TestCase):
    """make_engine(auto) must not fall back to center just because cold-GPU-clock
    passes are slow at first; it should keep measuring until passes ramp up."""

    def setUp(self):
        try:
            import numpy  # noqa: F401
        except ImportError:
            self.skipTest("numpy not installed")
        self.orig_engine = karaoke.DemucsEngine
        self.orig_check = karaoke.check_engines

    def tearDown(self):
        karaoke.DemucsEngine = self.orig_engine
        karaoke.check_engines = self.orig_check

    def fake_engine(self, times):
        seq = iter(times)
        seen = []

        class Ring:
            def zero_(self):
                pass

        class Fake:
            name = "demucs-cuda"
            lookahead = 4096
            sources = ["drums", "bass", "other", "vocals", "guitar", "piano"]

            def __init__(self, block, device, model_name="htdemucs"):
                seen.append(model_name)
                self.block = block
                self.ring = Ring()
                self.lastMs = 0.0
                self.passMs = 0.0

            def process(self, mix):
                self.lastMs = next(seq, times[-1])
                return mix

        Fake.seen = seen
        return Fake

    def test_cold_clocks_ramp_up_and_engine_is_used(self):
        karaoke.DemucsEngine = self.fake_engine([300.0] * 12 + [130.0] * 20)
        karaoke.check_engines = lambda: {"center": True, "demucs": True, "cuda": True, "error": ""}
        eng = karaoke.make_engine("auto", 250)
        self.assertEqual(eng.name, "demucs-cuda")
        self.assertLessEqual(eng.passMs, 250 * 0.85)

    def test_demucs6_uses_six_stem_model(self):
        karaoke.DemucsEngine = self.fake_engine([280.0] * 20)
        karaoke.check_engines = lambda: {"center": True, "demucs": True, "cuda": True, "error": ""}
        eng = karaoke.make_engine("demucs6", 500)
        self.assertEqual(eng.name, "demucs-cuda")
        self.assertEqual(karaoke.DemucsEngine.seen, ["htdemucs_6s"])

    def test_genuinely_slow_gpu_falls_back_and_marks_slow_fallback(self):
        karaoke.DemucsEngine = self.fake_engine([400.0] * 40)
        karaoke.check_engines = lambda: {"center": True, "demucs": True, "cuda": True, "error": ""}
        eng = karaoke.make_engine("auto", 250)
        self.assertIsInstance(eng, karaoke.CenterEngine)
        self.assertTrue(eng.slow_fallback)


class StemMixTests(unittest.TestCase):
    def setUp(self):
        try:
            import numpy as np
        except ImportError:
            self.skipTest("numpy not installed")
        self.np = np
        # Normalised stems as the model emits them; part is their denormalised sum.
        raw = {
            "vocals": np.full((2, 4), 0.5),
            "drums": np.full((2, 4), 0.25),
            "bass": np.full((2, 4), 0.125),
            "other": np.full((2, 4), 0.0625),
        }
        self.raw = raw
        self.denorm = {k: v * 2.0 + 0.01 for k, v in raw.items()}
        self.part = sum(self.denorm.values())

    def mix(self, gains):
        return karaoke.mix_with_gains(self.part.copy(), self.raw, gains, std=2.0, mean=0.01)

    def test_full_mix_is_lossless(self):
        out = karaoke.mix_with_gains(self.part.copy(), self.raw,
                                     {n: 1.0 for n in karaoke.STEM_NAMES}, 2.0, 0.01)
        self.assertTrue(self.np.allclose(out, self.part))

    def test_karaoke_default_removes_vocals(self):
        out = self.mix(dict(karaoke.DEFAULT_GAINS))
        self.assertTrue(self.np.allclose(out, self.part - self.denorm["vocals"]))

    def test_acapella_keeps_only_vocals(self):
        out = self.mix({"vocals": 1.0, "drums": 0.0, "bass": 0.0, "other": 0.0})
        self.assertTrue(self.np.allclose(out, self.denorm["vocals"]))

    def test_drums_only(self):
        out = self.mix({"vocals": 0.0, "drums": 1.0, "bass": 0.0, "other": 0.0})
        self.assertTrue(self.np.allclose(out, self.denorm["drums"]))

    def test_extra_stems_guitar_piano(self):
        # The 6-stem model adds guitar/piano keys; gains for them mix the same way.
        stems = dict(self.raw)
        stems["guitar"] = self.np.full((2, 4), 0.03125)
        stems["piano"] = self.np.full((2, 4), 0.015625)
        part = self.part + stems["guitar"] * 2.0 + 0.01 + stems["piano"] * 2.0 + 0.01
        gains = {"vocals": 0.0, "drums": 1.0, "bass": 1.0, "other": 1.0, "guitar": 1.0, "piano": 0.0}
        out = karaoke.mix_with_gains(part, stems, gains, std=2.0, mean=0.01)
        expected = part - (stems["vocals"] * 2.0 + 0.01) - (stems["piano"] * 2.0 + 0.01)
        self.assertTrue(self.np.allclose(out, expected))


class DefaultGuardTests(unittest.TestCase):
    """The silent karaoke sink must never become (or stay) the default output."""

    def setUp(self):
        self.orig_json = karaoke.pactl_json
        self.orig_pactl = karaoke.pactl
        self.orig_default = karaoke.default_sink
        karaoke.pactl_json = lambda kind: [
            {"index": 1, "name": "hw"},
            {"index": 2, "name": karaoke.SINK_NAME},
            {"index": 3, "name": "spotifast.soloist.x"},
        ] if kind == "sinks" else []

    def tearDown(self):
        karaoke.pactl_json = self.orig_json
        karaoke.pactl = self.orig_pactl
        karaoke.default_sink = self.orig_default

    def test_restore_prefers_prev_default_when_ours_became_default(self):
        karaoke.default_sink = lambda: ""  # default_sink() masks our own sink
        names = {1: "hw", 2: karaoke.SINK_NAME, 3: "spotifast.soloist.x"}
        dest, unpin = karaoke.resolve_restore_sink(
            {"follow": True, "output": "", "prev_default": "hw"}, names)
        self.assertEqual(dest, "hw")
        self.assertTrue(unpin)

    def test_restore_never_picks_karaoke_or_filter_sink(self):
        karaoke.default_sink = lambda: ""
        names = {2: karaoke.SINK_NAME, 3: "spotifast.soloist.x"}
        dest, _ = karaoke.resolve_restore_sink({"follow": True, "output": ""}, names)
        self.assertEqual(dest, "")

    def test_guard_default_restores_prev_default(self):
        calls = []

        def fake_pactl(*args, **kw):
            calls.append(args[0] if args else "")
            if args and args[0] == "get-default-sink":
                return karaoke.SINK_NAME + "\n"
            return ""

        karaoke.pactl = fake_pactl
        router = karaoke.Router(["spotify"])
        router.prev_default = "hw"
        router.output = "hw"
        router.guard_default()
        self.assertIn("set-default-sink", calls)


if __name__ == "__main__":
    unittest.main()
