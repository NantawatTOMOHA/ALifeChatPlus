"""
A-Life NPC Overhaul: NPC voices (speech out). Optional: the bridge runs fine without it (docs/PLAN-VOICE.md).

Engine: Piper (piper-tts, pip) with ONE multi-speaker model, en_US-libritts_r-medium (904 speakers, CC BY 4.0),
installed by the helper into %LOCALAPPDATA%\\ALifeNPCOverhaul\\voice (never the Workshop folder).
The GAME picks each NPC's voice once and locks it (ALifeVoiceCast.lua, global ModData): req.voice.id + delivery.
This file never picks a voice for an NPC that already has one; it only obeys. (No id yet = a stand-in for that line.)

Smooth + light:
  * own process (the bridge), BelowNormal priority (helper), onnxruntime capped at --tts-threads (default 1)
  * model loaded + warmed at start (no first-line lag)
  * sentence by sentence: sentence 1 plays while sentence 2 is made
  * even loudness (RMS), 15 ms fades (no clicks), short gap between lines, never two at once
  * queue: the one you talk to first; old background lines dropped, not stacked; one background line per --chatter-gap
  * fixed lines (mode "speak") cached as wav
  * radio lines band-passed with a little static; distance from the game sets the volume (desktop until the Java mod)
Playback: winsound (Windows, from memory, no temp files) else sounddevice.
"""
import hashlib
import io
import json
import os
import threading
import time
import wave

SR_DEFAULT = 22050
PRIO = {"reply": 0, "death": 0, "speak": 1, "gift": 1, "radio": 1, "react": 2, "ambient": 3, "chime": 3, "banter": 3}
BACKGROUND = 3


def default_voice_dir():
    base = os.environ.get("LOCALAPPDATA") or os.path.expanduser("~")
    return os.path.join(base, "ALifeNPCOverhaul", "voice")


def _h(s):
    return int(hashlib.sha1(str(s).encode("utf-8")).hexdigest()[:8], 16)


def _num(v, lo, hi, default):
    try:
        f = float(v)
    except (TypeError, ValueError):
        return default
    if f != f:  # NaN
        return default
    return min(hi, max(lo, f))


class Speaker:
    def __init__(self, args, log, push=None):
        self.a = args
        self.log = log
        self.push = push  # bridge -> game: "spoke" (uid, start ms, length ms) so the bubble lasts as long as the voice
        self.ok = False
        self.stop = False
        self.lock = threading.Condition()
        self.items = []          # waiting lines
        self.play_q = []         # ready audio chunks (bounded)
        self.last_bg = 0.0
        self.np = None
        self.voice = None
        self.sr = SR_DEFAULT
        self.n_speakers = 0
        self.tags = {}
        self.vdir = getattr(args, "voice_dir", "") or default_voice_dir()
        self.model = getattr(args, "tts_model", "") or os.path.join(self.vdir, "en_US-libritts_r-medium.onnx")
        self.cache_dir = os.path.join(self.vdir, "cache")
        self.threads = int(_num(getattr(args, "tts_threads", 1), 1, 8, 1))
        self.volume = _num(getattr(args, "voice_volume", 80), 0, 100, 80) / 100.0
        self.gap = _num(getattr(args, "chatter_gap", 20), 0, 600, 20)
        self.stale = _num(getattr(args, "stale_sec", 6), 1, 60, 6)
        self.metrics = {"said": 0, "dropped": 0, "cached": 0, "first_ms": []}
        try:
            self.ok = self._load()
        except Exception as e:
            self.log(f"voice: NPC voices off ({e})")
            self.ok = False
        if self.ok:
            threading.Thread(target=self._synth_loop, daemon=True).start()
            threading.Thread(target=self._play_loop, daemon=True).start()

    # ------------------------------------------------------------------ setup
    def _load(self):
        import numpy as np
        import onnxruntime
        from piper import PiperVoice
        from piper.config import PiperConfig
        self.np = np
        if not os.path.exists(self.model) or not os.path.exists(self.model + ".json"):
            self.log(f"voice: NPC voices off - voice model missing ({self.model}). Turn NPC voices on in the AI tab.")
            return False
        with open(self.model + ".json", encoding="utf-8") as f:
            cfg_d = json.load(f)
        self.n_speakers = int(cfg_d.get("num_speakers") or len(cfg_d.get("speaker_id_map") or {}) or 1)
        self.sr = int((cfg_d.get("audio") or {}).get("sample_rate") or SR_DEFAULT)
        so = onnxruntime.SessionOptions()
        so.intra_op_num_threads = self.threads
        so.inter_op_num_threads = 1
        sess = onnxruntime.InferenceSession(self.model, sess_options=so, providers=["CPUExecutionProvider"])
        self.voice = PiperVoice(config=PiperConfig.from_dict(cfg_d), session=sess)
        tp = os.path.join(os.path.dirname(os.path.abspath(__file__)), "voices", "libritts_r_tags.json")
        try:
            with open(tp, encoding="utf-8") as f:
                self.tags = json.load(f).get("voices") or {}
        except Exception:
            self.tags = {}
        t0 = time.time()
        for _ in self._chunks("Ready.", {"id": 0}):  # warm: first real line has no load lag
            pass
        os.makedirs(self.cache_dir, exist_ok=True)
        self.log(f"voice: NPC voices ready ({self.n_speakers} voices, {self.threads} thread(s), warm {int((time.time() - t0) * 1000)} ms)")
        return True

    # ------------------------------------------------------------------ the game's request -> one line
    def stand_in(self, uid, sex, age):
        """No locked voice yet (old save, first line): same rule as ALifeVoiceCast's fallback. Never saved here."""
        pool = [int(k) for k, v in self.tags.items() if v.get("ok", 1) and (sex not in ("f", "m") or v.get("sex") == sex)]
        if not pool:
            return _h(uid) % max(1, self.n_speakers)
        pool.sort()
        return pool[_h(uid) % len(pool)]

    def speak(self, uid, text, kind="reply", vz=None, radio=False):
        if not self.ok or not text or text.strip() in ("", "..."):
            return False
        vz = vz if isinstance(vz, dict) else {}
        sid = vz.get("id")
        try:
            sid = int(sid)
        except (TypeError, ValueError):
            sid = None
        if sid is None or sid < 0 or sid >= self.n_speakers:
            sid = self.stand_in(uid, vz.get("sex"), vz.get("age"))
        item = {
            "uid": str(uid), "text": text, "kind": kind, "prio": PRIO.get(kind, 2), "radio": bool(radio or kind == "radio"),
            "id": sid, "ls": _num(vz.get("ls"), 0.8, 1.3, 1.0), "ns": _num(vz.get("ns"), 0.2, 0.9, 0.667),
            "nw": _num(vz.get("nw"), 0.2, 1.2, 0.8), "pitch": _num(vz.get("pitch"), 0.9, 1.1, 1.0),
            "vol": _num(vz.get("vol"), 0, 1, 1.0), "t": time.time(),
        }
        if item["vol"] <= 0.02:
            return False
        with self.lock:
            now = time.time()
            if item["prio"] >= BACKGROUND:
                if now - self.last_bg < self.gap or any(i["prio"] >= BACKGROUND for i in self.items):
                    self.metrics["dropped"] += 1
                    return False
                self.last_bg = now
            self.items = [i for i in self.items if not (i["uid"] == item["uid"] and i["prio"] >= item["prio"])]  # newest line per NPC wins
            self.items.append(item)
            self.items.sort(key=lambda i: (i["prio"], i["t"]))
            while len(self.items) > 6:
                self.items.pop()
                self.metrics["dropped"] += 1
            self.lock.notify_all()
        return True

    # ------------------------------------------------------------------ audio work
    def _chunks(self, text, it):
        from piper import SynthesisConfig
        p = it.get("pitch", 1.0)
        cfg = SynthesisConfig(speaker_id=it.get("id", 0), length_scale=it.get("ls", 1.0) * p,
                              noise_scale=it.get("ns", 0.667), noise_w_scale=it.get("nw", 0.8))
        for ch in self.voice.synthesize(text, syn_config=cfg):
            yield ch.audio_float_array

    def shape(self, x, it):
        np = self.np
        x = np.asarray(x, dtype=np.float32)
        if x.size == 0:
            return x
        p = it.get("pitch", 1.0)
        if abs(p - 1.0) > 0.005:  # pitch up by p = play p faster; length_scale above already made it p slower
            n = max(1, int(len(x) / p))
            x = np.interp(np.linspace(0, len(x) - 1, n), np.arange(len(x)), x).astype(np.float32)
        if it.get("radio"):
            f = np.fft.rfft(x)
            hz = np.fft.rfftfreq(len(x), 1.0 / self.sr)
            f[(hz < 300) | (hz > 3400)] = 0
            x = np.fft.irfft(f, len(x)).astype(np.float32)
            x = np.tanh(x * 2.5) / np.tanh(2.5)
            x = x + np.random.default_rng(len(x)).normal(0, 0.012, len(x)).astype(np.float32)
        rms = float(np.sqrt(np.mean(x * x))) or 1e-6
        x = x * (0.1 / rms)  # even loudness: every voice at about -20 dBFS
        x = x * self.volume * it.get("vol", 1.0)
        x = np.clip(x, -0.95, 0.95)
        k = min(len(x) // 2, int(self.sr * 0.015))
        if k > 0:
            ramp = np.linspace(0, 1, k, dtype=np.float32)
            x[:k] *= ramp
            x[-k:] *= ramp[::-1]
        return x

    def _cache_path(self, it):
        key = f"{it['id']}|{it['ls']:.3f}|{it['ns']:.3f}|{it['nw']:.3f}|{it['pitch']:.3f}|{int(it['radio'])}|{it['text']}"
        return os.path.join(self.cache_dir, hashlib.sha1(key.encode("utf-8")).hexdigest()[:20] + ".npy")

    def _push_audio(self, x, it, last):
        with self.lock:
            while len(self.play_q) >= 3 and not self.stop:
                self.lock.wait(0.2)
            self.play_q.append((x, it, last))
            self.lock.notify_all()

    def _synth_loop(self):
        np = self.np
        while not self.stop:
            with self.lock:
                while not self.items and not self.stop:
                    self.lock.wait(0.5)
                if self.stop:
                    return
                it = self.items.pop(0)
            if it["prio"] >= BACKGROUND and time.time() - it["t"] > self.stale:
                self.metrics["dropped"] += 1  # a late background line is worse than none
                continue
            try:
                t0 = time.time()
                cp = self._cache_path(it) if it["kind"] == "speak" else None
                if cp and os.path.exists(cp):
                    self.metrics["cached"] += 1
                    x = self.shape(np.load(cp), {**it, "pitch": 1.0, "radio": False})
                    with self.lock:
                        it["total"] = len(x) / self.sr + 0.25
                    self._push_audio(x, it, True)
                    self._report(it)
                    continue
                text = it["text"].replace("*kssht*", ", ").replace("*", "")
                raw, first, total = [], True, 0.0
                gen = self._chunks(text, it)
                prev = next(gen, None)
                while prev is not None:
                    nxt = next(gen, None)
                    if cp:
                        raw.append(prev)
                    if first:
                        self.metrics["first_ms"] = (self.metrics["first_ms"] + [int((time.time() - t0) * 1000)])[-20:]
                        first = False
                    x = self.shape(prev, it)
                    total += len(x) / self.sr + (0.25 if nxt is None else 0.12)
                    self._push_audio(x, it, nxt is None)
                    prev = nxt
                with self.lock:
                    it["total"] = total
                self._report(it)
                if cp and raw:
                    joined = np.concatenate([self.shape_raw_pitch(r, it) for r in raw])
                    self._save_cache(cp, joined, it)
            except Exception as e:
                self.log(f"voice: TTS failed: {e}")

    def shape_raw_pitch(self, x, it):
        """Cache holds radio-free audio with pitch done (loudness/volume applied at play time)."""
        np = self.np
        x = np.asarray(x, dtype=np.float32)
        p = it.get("pitch", 1.0)
        if abs(p - 1.0) > 0.005 and x.size:
            n = max(1, int(len(x) / p))
            x = np.interp(np.linspace(0, len(x) - 1, n), np.arange(len(x)), x).astype(np.float32)
        gap = np.zeros(int(self.sr * 0.12), dtype=np.float32)
        return np.concatenate([x, gap])

    def _save_cache(self, cp, x, it):
        try:
            if it.get("radio"):
                return
            self.np.save(cp, x)
            files = sorted((os.path.join(self.cache_dir, f) for f in os.listdir(self.cache_dir)), key=os.path.getmtime)
            for f in files[:-300]:
                os.remove(f)
        except Exception:
            pass

    def wav_bytes(self, x):
        np = self.np
        pcm = (np.clip(x, -1, 1) * 32767).astype(np.int16).tobytes()
        b = io.BytesIO()
        with wave.open(b, "wb") as wf:
            wf.setnchannels(1)
            wf.setsampwidth(2)
            wf.setframerate(self.sr)
            wf.writeframes(pcm)
        return b.getvalue()

    def _play(self, x):
        try:
            import winsound
            winsound.PlaySound(self.wav_bytes(x), winsound.SND_MEMORY)
            return
        except ImportError:
            pass
        try:
            import sounddevice as sd
            sd.play(x, self.sr)
            sd.wait()
        except Exception as e:
            self.log(f"voice: playback failed: {e}")

    def _play_loop(self):
        np = self.np
        while not self.stop:
            with self.lock:
                while not self.play_q and not self.stop:
                    self.lock.wait(0.5)
                if self.stop:
                    return
                x, it, last = self.play_q.pop(0)
                self.lock.notify_all()
                if "start" not in it:
                    it["start"] = time.time()
            self._report(it)
            pause = 0.25 if last else 0.12  # between lines / between sentences
            self._play(np.concatenate([x, np.zeros(int(self.sr * pause), dtype=np.float32)]))
            if last:
                self.metrics["said"] += 1

    def _report(self, it):
        """Once per line, when both are known: when the voice started and how long it is -> the game's bubble."""
        with self.lock:
            if it.get("reported") or "start" not in it or "total" not in it:
                return
            it["reported"] = True
        if self.push is not None:
            try:
                self.push("spoke", it["uid"], [str(int(it["start"] * 1000)), str(int(it["total"] * 1000))])
            except Exception as e:
                self.log(f"voice: could not tell the game the line length: {e}")

    def close(self):
        self.stop = True
        with self.lock:
            self.lock.notify_all()
