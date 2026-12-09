import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Sources"))
import cns_moods as cm  # noqa: E402


def unit(v):
    v = np.asarray(v, dtype=np.float64)
    return v / np.linalg.norm(v)


class SpeechRuns(unittest.TestCase):
    def test_pauses_split_runs_and_short_runs_drop(self):
        hop = cm.HOP
        v = [False] * 10 + [True] * 100 + [False] * 20 + [True] * 30 + [False] * 5 + [True] * 10 + [False] * 30 + [True] * 20
        runs = cm.speech_runs(v, hop)
        # 3 s run, then 0.9 s + short gap (0.15 s) + 0.3 s joined into one 1.35 s run (< 1.5 s: dropped), then 0.6 s dropped
        self.assertEqual(runs, [(10, 110)])

    def test_long_run_is_split_at_its_longest_pause(self):
        v = [True] * 300 + [False] * 8 + [True] * 300   # 9 s + 0.24 s pause (shorter than min_pause) + 9 s
        runs = cm.speech_runs(v, cm.HOP, max_len=14.0)
        self.assertEqual(len(runs), 2)
        self.assertTrue(all((b - a) * cm.HOP <= 14.0 for a, b in runs))
        self.assertTrue(300 <= runs[0][1] <= 308)


class Cluster(unittest.TestCase):
    def test_two_people(self):
        rng = np.random.default_rng(0)
        a, b = unit(rng.normal(size=192)), unit(rng.normal(size=192))
        prints = [unit(a + 0.035 * rng.normal(size=192)) for _ in range(5)] + [unit(b + 0.035 * rng.normal(size=192)) for _ in range(4)]
        labels = cm.cluster(prints)
        self.assertEqual([int(x) for x in labels], [0] * 5 + [1] * 4)

    def test_one_person_at_two_pitches_merges(self):
        rng = np.random.default_rng(1)
        a = unit(rng.normal(size=192))
        shift = unit(rng.normal(size=192))
        low = [unit(a + 0.035 * rng.normal(size=192)) for _ in range(4)]
        high = [unit(a + 0.55 * shift + 0.035 * rng.normal(size=192)) for _ in range(4)]   # centres ~0.87 alike
        self.assertEqual(len(set(cm.cluster(low + high))), 1)

    def test_empty_and_single(self):
        self.assertEqual(len(cm.cluster([])), 0)
        self.assertEqual(list(cm.cluster([unit([1, 0, 0])])), [0])


class Windows(unittest.TestCase):
    def test_joins_runs_of_one_speaker_up_to_the_limits(self):
        f = lambda s: int(round(s / cm.HOP))   # noqa: E731
        runs = [(f(0), f(3)), (f(3.5), f(7)), (f(7.4), f(9)), (f(20), f(24)), (f(24.5), f(26))]
        labels = [0, 0, 1, 0, 0]
        w = cm.windows(runs, labels, 0)
        self.assertEqual(w[0], (f(0), f(7)))         # 3 s + 3.5 s joined (pause 0.5 s), ≥ 6 s: closed
        self.assertEqual(w[1], (f(20), f(26)))       # the other speaker breaks the chain
        self.assertTrue(all((b - a) * cm.HOP <= 14.0 for a, b in w))

    def test_short_lone_runs(self):
        f = lambda s: int(round(s / cm.HOP))   # noqa: E731
        self.assertEqual(cm.windows([(f(0), f(2))], [0], 0), [])            # 2 s alone: too short to clone from
        self.assertEqual(cm.windows([(f(0), f(4))], [0], 0), [(f(0), f(4))])


class PickMoods(unittest.TestCase):
    def feats(self):
        names = cm.FEATURES
        base = {k: 0.0 for k in names}
        out = []
        for mood in cm.MOOD_IDS:   # one window placed exactly on each profile (in z-units of a spread-out set)
            f = dict(base)
            for k, v in zip(names, cm.PROFILES[mood]):
                f[k] = v
            out.append(f)
        return out

    def test_each_mood_leads_with_its_own_window(self):
        picks = cm.pick_moods(self.feats())
        for i, mood in enumerate(cm.MOOD_IDS):
            self.assertEqual(len(picks[mood]), 3)
        leaders = [picks[m][0] for m in cm.MOOD_IDS]
        self.assertEqual(len(set(leaders)), len(leaders))   # no window leads two moods

    def test_fewer_windows_than_moods(self):
        picks = cm.pick_moods(self.feats()[:2])
        self.assertTrue(all(len(v) <= 2 for v in picks.values()))
        self.assertEqual(cm.pick_moods([]), {m: [] for m in cm.MOOD_IDS})


class Prosody(unittest.TestCase):
    def test_higher_and_livelier_tone_reads_higher_and_wider(self):
        sr = cm.SR
        t = np.arange(int(sr * 3)) / sr

        def voice(f0, depth):
            f = f0 * 2 ** (depth * np.sin(2 * np.pi * 0.7 * t) / 12)   # melody of ±depth semitones
            ph = 2 * np.pi * np.cumsum(f) / sr
            syll = (np.sin(2 * np.pi * 4 * t) > -0.3).astype(np.float32)   # 4 "syllables" a second
            return (0.3 * syll * (np.sin(ph) + 0.4 * np.sin(2 * ph))).astype(np.float32)
        flat, lively = cm.prosody(voice(110, 1)), cm.prosody(voice(150, 5))
        self.assertGreater(lively["pitch"], flat["pitch"] + 3)
        self.assertGreater(lively["range"], flat["range"] + 3)
        self.assertIsNone(cm.prosody(np.zeros(sr * 2, np.float32)))


if __name__ == "__main__":
    unittest.main()
