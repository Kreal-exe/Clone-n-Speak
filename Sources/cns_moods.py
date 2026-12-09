"""Moods of one voice from a long recording (Clone'n'Speak 2.1).

A cloned voice takes its feeling from its sample, so a voice gets one sample per mood. This module finds them in a long
recording (an interview, a podcast, a show) without any extra model:

1. speech runs: the recording is cut in its pauses into runs of 1.5…14 s;
2. who speaks: every run gets a voice print (the ECAPA model the app already uses for likeness, passed in as
   `voice_print`); the prints are grouped by average-linkage clustering on cosine distance, so each group is one person.
   The person is the one most like the voice's own sample when there is one, else the one who speaks the most;
3. windows: consecutive runs of that person are joined into 6…14 s stretches that start and end in pauses;
4. mood: every window is described by its prosody — pitch, pitch range (melody), loudness, syllable rate and
   brightness — as z-scores against that person's own average, and compared with a profile per mood (cheerful = higher,
   wider, faster, brighter; sad = lower, flatter, quieter, slower…). Each mood gets its three closest windows; one window
   leads only one mood.

The moods are picked by intonation, not by an emotion model: the app says so and plays every candidate, so the choice
is made by ear. Python 3.9 compatible; numpy and scipy are imported inside the functions.
"""
import cns_core as core

SR = 24000
HOP = 0.03                     # frames_db frame
MOOD_IDS = ["neutral", "calm", "cheerful", "energetic", "serious", "warm", "sad", "storyteller"]
FEATURES = ["pitch", "range", "energy", "rate", "bright", "pause"]
# loudness depends on the microphone as much as on the mood, and the rate is a rough count of vowel peaks: both weigh less
WEIGHTS = (1.0, 1.0, 0.5, 0.7, 0.8, 0.8)
# z-score profile of each mood against the speaker's own average: pitch, melody range, loudness, syllable rate,
# brightness, share of pauses
PROFILES = {
    "neutral":     (0.0, 0.0, 0.0, 0.0, 0.0, 0.0),
    "calm":        (-0.3, -0.6, -0.8, -0.7, -0.3, 0.6),
    "cheerful":    (0.9, 0.9, 0.5, 0.4, 0.6, -0.4),
    "energetic":   (0.5, 0.6, 1.1, 0.9, 0.6, -0.7),
    "serious":     (-0.6, -0.8, 0.2, -0.1, 0.0, 0.3),
    "warm":        (-0.3, 0.2, -0.4, -0.3, -0.7, 0.3),
    "sad":         (-0.7, -0.9, -1.0, -0.9, -0.4, 0.8),
    "storyteller": (0.1, 1.0, -0.1, -0.5, -0.1, 0.5),
}
MAX_MINUTES = 90


def speech_runs(voiced, hop=HOP, min_pause=0.3, min_len=1.5, max_len=14.0):
    """[(a, b)] frame ranges of speech: voiced frames joined across pauses shorter than `min_pause`, runs longer than
    `max_len` split at their longest inner pause (or in half when there is none), runs shorter than `min_len` dropped."""
    import numpy as np
    v = np.asarray(voiced, bool)
    runs, start, gap = [], None, 0
    need = max(1, int(round(min_pause / hop)))
    for i, x in enumerate(v):
        if x:
            if start is None:
                start = i
            gap = 0
        elif start is not None:
            gap += 1
            if gap >= need:
                runs.append((start, i - gap + 1))
                start, gap = None, 0
    if start is not None:
        runs.append((start, len(v) - gap))
    out, hi = [], int(max_len / hop)

    def split(a, b):
        if b - a <= hi:
            out.append((a, b))
            return
        inner = v[a:b]
        best, run, best_mid = 0, 0, (a + b) // 2
        for k in range(1, len(inner) - 1):
            run = run + 1 if not inner[k] else 0
            if run > best:
                best, best_mid = run, a + k - run // 2
        split(a, best_mid)
        split(best_mid, b)
    for a, b in runs:
        split(a, b)
    return [(a, b) for a, b in out if (b - a) * hop >= min_len]


def cluster(prints, threshold=0.45):
    """Speaker label per voice print (unit vectors): average linkage on cosine distance, cut at `threshold`
    (0.45 ≈ likeness 0.55). Labels are 0, 1, 2… in order of first appearance."""
    import numpy as np
    p = np.asarray(prints, dtype=np.float64)
    if len(p) == 0:
        return np.zeros(0, int)
    if len(p) == 1:
        return np.zeros(1, int)
    from scipy.cluster.hierarchy import fcluster, linkage
    from scipy.spatial.distance import pdist
    raw = fcluster(linkage(pdist(p, "cosine"), "average"), t=threshold, criterion="distance")
    # one person speaking higher or lower can split in two: groups whose centres are alike (≥ 1 - threshold - 0.05) merge
    while True:
        ids = sorted(set(int(r) for r in raw))
        cent = {i: p[raw == i].mean(axis=0) for i in ids}
        cent = {i: c / (np.linalg.norm(c) + 1e-9) for i, c in cent.items()}
        pair = max(((a, b) for k, a in enumerate(ids) for b in ids[k + 1:]), key=lambda ab: float(np.dot(cent[ab[0]], cent[ab[1]])), default=None)
        if pair is None or float(np.dot(cent[pair[0]], cent[pair[1]])) < 1.0 - threshold - 0.05:
            break
        raw = np.where(raw == pair[1], pair[0], raw)
    order, labels = {}, []
    for r in raw:
        labels.append(order.setdefault(int(r), len(order)))
    return np.array(labels, int)


def windows(runs, labels, who, hop=HOP, lo=6.0, hi=14.0, max_gap=1.2):
    """[(a, b)] frame ranges of `lo`…`hi` s made of consecutive runs of speaker `who`, joined while the pause between
    them is under `max_gap` s. A lone run of 3 s or more is kept too, so a recording of short answers still gives windows."""
    out, cur = [], None
    for (a, b), lab in zip(runs, labels):
        if lab != who:
            if cur:
                out.append(cur)
            cur = None
            continue
        if cur and (a - cur[1]) * hop <= max_gap and (b - cur[0]) * hop <= hi:
            cur = (cur[0], b)
        else:
            if cur:
                out.append(cur)
            cur = (a, b)
        if (cur[1] - cur[0]) * hop >= lo:
            out.append(cur)
            cur = None
    if cur:
        out.append(cur)
    return [(a, b) for a, b in out if (b - a) * hop >= min(lo, 3.0)]


def prosody(wav, sr=SR):
    """Features of one stretch of speech: pitch (semitones re 100 Hz, median), range (semitones, 10th…90th percentile),
    energy (dB of the voiced frames), rate (syllable-like loudness peaks per second) and bright (share of the
    spectrum above 2 kHz). None when the stretch has too little voice to say."""
    import numpy as np
    from scipy.ndimage import uniform_filter1d
    from scipy.signal import find_peaks
    x = np.asarray(wav, dtype=np.float32)
    if len(x) < sr:
        return None
    f0 = core.track_f0(x, sr, 0.01)
    v = f0[f0 > 0]
    if len(v) < 30:
        return None
    st = 12 * np.log2(v / 100.0)
    db = core.frames_db(x, sr)
    voiced = db > max(np.percentile(db, 10) + 10, -55)
    if not voiced.any():
        return None
    # syllable-like vowel peaks (vowel band 250–2500 Hz, dB every 5 ms) on voiced frames, per second of voice
    from scipy.signal import butter, sosfiltfilt
    band = sosfiltfilt(butter(4, [250, 2500], btype="band", fs=sr, output="sos"), x.astype(np.float64))
    h = int(sr * 0.005)
    m = len(band) // h
    env = uniform_filter1d(20 * np.log10(np.sqrt((band[: m * h].reshape(m, h) ** 2).mean(axis=1) + 1e-12) + 1e-6), 4)
    on = np.repeat(f0 > 0, 2)[: m]
    peaks, _ = find_peaks(env, prominence=2.0, distance=int(0.10 / 0.005))
    floor = np.percentile(env, 30)
    nuclei = sum(1 for k in peaks if k < len(on) and on[k] and env[k] > floor)
    spec = np.abs(np.fft.rfft(x * np.hanning(len(x))))
    freqs = np.fft.rfftfreq(len(x), 1.0 / sr)
    return {"pitch": float(np.median(st)), "range": float(np.percentile(st, 90) - np.percentile(st, 10)),
            "energy": float(np.mean(db[voiced])), "rate": float(nuclei / max(0.5, (f0 > 0).sum() * 0.01)),
            "bright": float(spec[freqs > 2000].sum() / (spec.sum() + 1e-9)), "pause": float(1.0 - voiced.mean())}


def pick_moods(feats, top=3):
    """{mood: [index into feats]} — the `top` windows closest to each mood profile. Features are z-scored over all
    windows first (the speaker's own average is 0). Each window leads at most one mood (the one it fits best), so the
    first candidates differ; later candidates may repeat."""
    import numpy as np
    if not feats:
        return {m: [] for m in MOOD_IDS}
    X = np.array([[f[k] for k in FEATURES] for f in feats], dtype=np.float64)
    sd = X.std(axis=0)
    Z = (X - X.mean(axis=0)) / np.where(sd > 1e-6, sd, 1.0)
    W = np.array(WEIGHTS)
    D = np.stack([np.sqrt((W * (Z - np.array(PROFILES[m])) ** 2).sum(axis=1)) for m in MOOD_IDS], axis=1)   # windows × moods
    order = {m: list(np.argsort(D[:, j], kind="stable")) for j, m in enumerate(MOOD_IDS)}
    leads, taken = {}, set()
    # moods by how clearly their best window fits them (smallest distance first) pick their leader in turn
    for j in np.argsort(D.min(axis=0), kind="stable"):
        m = MOOD_IDS[j]
        lead = next((i for i in order[m] if i not in taken), None)
        if lead is not None:
            leads[m] = int(lead)
            taken.add(lead)
    out = {}
    for m in MOOD_IDS:
        rest = [int(i) for i in order[m] if i != leads.get(m)]
        out[m] = ([leads[m]] if m in leads else []) + rest[: top - (1 if m in leads else 0)]
    return out


def distance(feat, feats, mood):
    """How far one window is from a mood profile, in z-units over `feats` (lower is closer)."""
    import numpy as np
    X = np.array([[f[k] for k in FEATURES] for f in feats], dtype=np.float64)
    sd = X.std(axis=0)
    z = (np.array([feat[k] for k in FEATURES]) - X.mean(axis=0)) / np.where(sd > 1e-6, sd, 1.0)
    return float(np.sqrt((np.array(WEIGHTS) * (z - np.array(PROFILES[mood])) ** 2).sum()))


def mine(wav, voice_print, sr=SR, reference_print=None, speaker=None, progress=None, cache=None):
    """The whole analysis of a long recording. Returns {"speakers": [{index, seconds, likeness, preview: (a, b)}],
    "speaker": chosen index, "candidates": {mood: [{"start", "end", "distance"}]}} with times in seconds.
    `cache` (a dict kept by the caller) holds the speech runs and labels, so choosing another speaker is instant."""
    import numpy as np
    progress = progress or (lambda v, msg=None, **kw: None)
    x = np.asarray(wav, dtype=np.float32)
    if len(x) / sr > MAX_MINUTES * 60:
        raise core.AudioInputError("too_long", "The recording is longer than {m} minutes. Cut it shorter first.".format(m=MAX_MINUTES))
    n = int(sr * HOP)
    if cache is not None and cache.get("n") == len(x):
        runs, labels, prints = cache["runs"], cache["labels"], cache["prints"]
    else:
        progress(0.02, "Finding speech…")
        db = core.frames_db(x, sr)
        voiced = db > max(np.percentile(db, 10) + 10, -55)
        runs = speech_runs(voiced)
        if not runs:
            raise core.AudioInputError("no_speech", "No speech found in the recording.")
        prints = []
        for i, (a, b) in enumerate(runs):
            prints.append(voice_print(x[a * n: b * n]))
            if i % 8 == 0:
                progress(0.05 + 0.7 * i / len(runs), "Telling the voices apart · {i} of {n}", i=i + 1, n=len(runs))
        prints = np.array(prints)
        labels = cluster(prints)
        if cache is not None:
            cache.update(n=len(x), runs=runs, labels=labels, prints=prints)
    speakers = []
    for lab in sorted(set(int(v) for v in labels)):
        idx = [i for i, v in enumerate(labels) if v == lab]
        secs = sum((runs[i][1] - runs[i][0]) * HOP for i in idx)
        centre = prints[idx].mean(axis=0)
        centre = centre / (np.linalg.norm(centre) + 1e-9)
        like = float(np.dot(centre, reference_print)) if reference_print is not None else None
        longest = max(idx, key=lambda i: runs[i][1] - runs[i][0])
        speakers.append({"index": lab, "seconds": round(secs, 1), "likeness": None if like is None else round(like, 3),
                         "preview": (round(runs[longest][0] * HOP, 2), round(runs[longest][1] * HOP, 2))})
    speakers.sort(key=lambda s: -s["seconds"])
    speakers = [s for s in speakers if s["seconds"] >= 3.0] or speakers[:1]
    if speaker is None or speaker not in [s["index"] for s in speakers]:
        liked = [s for s in speakers if s["likeness"] is not None and s["likeness"] >= 0.5]
        speaker = max(liked, key=lambda s: s["likeness"])["index"] if liked else speakers[0]["index"]
    progress(0.8, "Listening to the intonation…")
    wins = windows(runs, labels, speaker)
    feats, kept = [], []
    for a, b in wins:
        f = prosody(x[a * n: b * n], sr)
        if f:
            feats.append(f)
            kept.append((a, b))
    picks = pick_moods(feats)
    cands = {}
    for m, idx in picks.items():
        cands[m] = [{"start": round(kept[i][0] * HOP, 2), "end": round(kept[i][1] * HOP, 2),
                     "distance": round(distance(feats[i], feats, m), 2)} for i in idx]
    progress(0.95, None)
    return {"speakers": speakers, "speaker": speaker, "candidates": cands, "windows": len(kept)}
