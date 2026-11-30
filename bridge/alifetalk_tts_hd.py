"""
A-Life NPC Overhaul: HD NPC voices (Chatterbox). Optional, NVIDIA only. docs/PLAN-VOICE-HD.md.

Same job as alifetalk_tts.Speaker (Piper), same interface: speak(uid, text, kind, vz, radio), push "spoke", metrics.
Engine: Chatterbox (Resemble AI, MIT), standard model, cloning REAL readers (bridge/voices/hd_refs, LibriSpeech
test-clean, CC BY 4.0). Installed by the helper into %LOCALAPPDATA%\\ALifeNPCOverhaul\\voice_hd (job voice_install_hd).
The GAME picks + locks each NPC's HD voice (ALifeVoiceCast slot "hd"): req.voice.hd = {id, ex}. Never picked here
(no lock yet = a stand-in by sex for that line, never saved).

Light recipe (measured on a 5070 Ti, Nov 28):
  * T3 weights bf16 + autocast; static KV cache + ONE CUDA graph for the per-token step (FastT3)
  * s3gen flow estimator: fp16 weights + CUDA graph per length bucket (GraphEstimator), 5 steps; s3gen outside autocast
  * each line = ONE generation (no per-sentence split: splitting makes random noises), audio STREAMED out of it:
    vocode every 50 tokens (first after 25), emit the new tail with a 30 ms crossfade -> first sound ~0.26 s
  * playback through one sounddevice stream (gapless); pre-buffer grows by itself if this GPU is slower than real time
Piper (if installed) covers: lines before HD is loaded, background chatter (unless --hd-chatter), any HD failure.
Chatterbox puts Resemble AI's Perth watermark (inaudible) in what it makes: kept (--hd-watermark 0 turns it off).
"""
import collections
import hashlib
import json
import os
import queue
import re
import threading
import time

SR = 24000
TOK_HZ = 25
SAMP_PER_TOK = SR // TOK_HZ
PRIO = {"reply": 0, "death": 0, "speak": 1, "gift": 1, "radio": 1, "react": 2, "ambient": 3, "chime": 3, "banter": 3}
BACKGROUND = 3
# mood -> (exaggeration, cfg). Joe: MILD only (1.0+ / cfg <= 0.3 = "all fucked up"). Overridable: --hd-emotion
EMOTION_DEFAULT = "calm=0.5/0.5,worried=0.6/0.5,angry=0.75/0.45,scared=0.7/0.45,grief=0.6/0.5,happy=0.6/0.5"


def default_hd_dir():
    base = os.environ.get("LOCALAPPDATA") or os.path.expanduser("~")
    return os.path.join(base, "ALifeNPCOverhaul", "voice_hd")


def _h(s):
    return int(hashlib.sha1(str(s).encode("utf-8")).hexdigest()[:8], 16)


def _num(v, lo, hi, default):
    try:
        f = float(v)
    except (TypeError, ValueError):
        return default
    if f != f:
        return default
    return min(hi, max(lo, f))


def parse_emotion(spec):
    """'calm=0.5/0.5,angry=0.75/0.45' -> {mood: (ex, cfg)}; bad parts ignored; values clamped to the mild range."""
    out = {}
    for part in str(spec or "").split(","):
        if "=" not in part:
            continue
        k, v = part.split("=", 1)
        ab = v.split("/")
        if len(ab) != 2:
            continue
        ex, cfg = _num(ab[0], 0.25, 1.0, None), _num(ab[1], 0.3, 0.7, None)
        if ex is not None and cfg is not None:
            out[k.strip().lower()] = (ex, cfg)
    return out


MOOD_WORDS = (  # first match wins
    ("scared", ("scared", "afraid", "terrified", "panic", "fear", "frightened", "hunted")),
    ("angry", ("angry", "furious", "rage", "livid", "hostile", "mad at", "hate")),
    ("grief", ("grief", "griev", "mourning", "sad", "heartbroken", "loss", "lost ")),
    ("worried", ("worried", "nervous", "anxious", "uneasy", "tense", "on edge", "hungry", "hurt", "sick", "pain")),
    ("happy", ("happy", "cheerful", "glad", "relieved", "excited", "good mood")),
)


def mood_of(kind, vz):
    """Which mild emotion this line gets: from the reply (tone, gesture) and how the NPC feels (mood, loss)."""
    vz = vz if isinstance(vz, dict) else {}
    tone = str(vz.get("tone") or "").upper()
    gesture = str(vz.get("gesture") or "").lower()
    mood = str(vz.get("mood") or "").lower()
    if kind == "death":
        return "scared"
    if tone == "THREATEN" or gesture == "angry":
        return "angry"
    if gesture == "nervous":
        return "scared" if any(w in mood for w in MOOD_WORDS[0][1]) else "worried"
    for name, words in MOOD_WORDS:
        if any(w in mood for w in words):
            return name
    if vz.get("loss"):
        return "grief"
    if tone in ("INSULT", "GO_AWAY"):
        return "angry"
    if tone in ("COMPLIMENT", "I_AM_FRIENDLY", "THANKS") or gesture == "friendly":
        return "happy"
    return "calm"


def split_long(text, max_chars=220, min_part=80):
    """Lines are made in ONE generation. Only a very long line is cut in two, at the sentence end nearest the middle,
    and only if both halves stay long (short bits alone = junk sounds)."""
    if len(text) <= max_chars:
        return [text]
    cuts = [m.end() for m in re.finditer(r"[.!?]\s+", text)]
    best = None
    for c in cuts:
        if c >= min_part and len(text) - c >= min_part and (best is None or abs(c - len(text) / 2) < abs(best - len(text) / 2)):
            best = c
    if best is None:
        return [text]
    return [text[:best].strip(), text[best:].strip()]


# ---------------------------------------------------------------------------------------------- speed pieces
def t3_dtype(torch):
    """bf16 on RTX 30 and newer (sm 8.0+). RTX 20 / GTX 16 (sm 7.5) have no bf16 math: fp16 there (UNVERIFIED:
    no Turing card tested; fp16 Llama can overflow - if lines come out as noise on those cards, report it)."""
    try:
        if torch.cuda.get_device_capability(0) >= (8, 0) and torch.cuda.is_bf16_supported():
            return torch.bfloat16
    except Exception:
        pass
    return torch.float16


def build_fast(torch):
    """Classes that need torch (imported late: the bridge starts without it)."""
    import torch.nn.functional as F  # noqa: F401
    from transformers.cache_utils import StaticCache
    from transformers.generation.logits_process import MinPLogitsWarper, RepetitionPenaltyLogitsProcessor, TopPLogitsWarper

    class FastT3:
        """T3.inference for English + CFG, minus per-step waste: static cache + one CUDA graph per token step."""

        def __init__(self, t3, max_cache=640):
            self.t3, self.dev, self.llama = t3, t3.device, t3.tfmr
            self.max_cache = max_cache
            self.graph = None
            self.cache = None

        def _step(self, emb, pos):
            out = self.llama(inputs_embeds=emb, past_key_values=self.cache, cache_position=pos, use_cache=True)
            h = out.last_hidden_state if hasattr(out, "last_hidden_state") else out[0]
            return self.t3.speech_head(h[:, -1, :])

        def _capture(self, dim, dtype):
            self.s_emb = torch.zeros(2, 1, dim, device=self.dev, dtype=dtype)
            self.s_pos = torch.zeros(1, device=self.dev, dtype=torch.long)
            s = torch.cuda.Stream()
            s.wait_stream(torch.cuda.current_stream())
            with torch.cuda.stream(s):
                for _ in range(2):
                    self.s_out = self._step(self.s_emb, self.s_pos)
            torch.cuda.current_stream().wait_stream(s)
            self.graph = torch.cuda.CUDAGraph()
            with torch.cuda.graph(self.graph):
                self.s_out = self._step(self.s_emb, self.s_pos)

        def _prefill(self, inp):
            L = inp.size(1)
            out = self.llama(inputs_embeds=inp, past_key_values=self.cache, cache_position=torch.arange(L, device=self.dev), use_cache=True)
            h = out.last_hidden_state if hasattr(out, "last_hidden_state") else out[0]
            return self.t3.speech_head(h[:, -1, :])

        @torch.inference_mode()
        def inference(self, *, t3_cond, text_tokens, max_new_tokens=1000, temperature=0.8, cfg_weight=0.5,
                      repetition_penalty=1.2, min_p=0.05, top_p=1.0, on_tokens=None, **_):
            t3, hp = self.t3, self.t3.hp
            text_tokens = torch.atleast_2d(text_tokens).to(dtype=torch.long, device=self.dev)
            init = hp.start_speech_token * torch.ones_like(text_tokens[:, :1])
            embeds, _ = t3.prepare_input_embeds(t3_cond=t3_cond, text_tokens=text_tokens, speech_tokens=init, cfg_weight=cfg_weight)
            bos = torch.tensor([[hp.start_speech_token]], dtype=torch.long, device=self.dev)
            bos_e = t3.speech_emb(bos) + t3.speech_pos_emb.get_fixed_embedding(0)
            inp = torch.cat([embeds, torch.cat([bos_e, bos_e])], dim=1)
            L = inp.size(1)
            if self.cache is None:
                self.cache = StaticCache(config=self.llama.config, max_cache_len=self.max_cache)
            self.cache.reset()
            logits_step = self._prefill(inp)
            if self.graph is None:
                self._capture(inp.size(-1), inp.dtype)
                self.cache.reset()  # capture wrote garbage at position 0
                logits_step = self._prefill(inp)
            rep = RepetitionPenaltyLogitsProcessor(penalty=float(repetition_penalty))
            minp, topp = MinPLogitsWarper(min_p=min_p), TopPLogitsWarper(top_p=top_p)
            gen, pred = bos.clone(), []
            cfg = torch.tensor(cfg_weight, device=self.dev, dtype=logits_step.dtype)
            self.truncated = False
            for i in range(max_new_tokens):
                if L + i >= self.max_cache - 1:
                    self.truncated = True
                    break
                cond, unc = logits_step[0:1], logits_step[1:2]
                lg = rep(gen, cond + cfg * (cond - unc))
                if temperature != 1.0:
                    lg = lg / temperature
                lg = topp(gen, minp(gen, lg))
                nxt = torch.multinomial(torch.softmax(lg, dim=-1), 1)
                pred.append(nxt)
                gen = torch.cat([gen, nxt], dim=1)
                if nxt.item() == hp.stop_speech_token:
                    break
                if on_tokens is not None:
                    on_tokens(pred, False)
                e = t3.speech_emb(nxt) + t3.speech_pos_emb.get_fixed_embedding(i + 1)
                self.s_emb.copy_(torch.cat([e, e]))
                self.s_pos.fill_(L + i)
                self.graph.replay()
                logits_step = self.s_out
            if on_tokens is not None:
                on_tokens(pred, True)
            return torch.cat(pred, dim=1) if pred else torch.zeros(1, 0, dtype=torch.long, device=self.dev)

    def patch_decoder_mask():
        """The decoder's mask helper calls .item() (a host sync: breaks graph capture). Same result without it."""
        from chatterbox.models.s3gen import decoder as dmod
        if getattr(dmod.add_optional_chunk_mask, "_alife", False):
            return
        orig = dmod.add_optional_chunk_mask

        def f(xs, masks, use_dynamic_chunk, use_dynamic_left_chunk, decoding_chunk_size, static_chunk_size,
              num_decoding_left_chunks, enable_full_context=True):
            if use_dynamic_chunk or static_chunk_size > 0:
                return orig(xs, masks, use_dynamic_chunk, use_dynamic_left_chunk, decoding_chunk_size, static_chunk_size,
                            num_decoding_left_chunks, enable_full_context)
            return masks | (masks.sum(dim=-1, keepdim=True) == 0)
        f._alife = True
        dmod.add_optional_chunk_mask = f

    class GraphEstimator:
        """Flow estimator: ~65 ms a call whatever the length (launch overhead). fp16 + one CUDA graph per length
        bucket, inputs end-padded (causal convs + masked attention: real frames never see the padding)."""

        def __init__(self, estimator, bucket=128, max_frames=2048, half=torch.float16):
            self.est, self.orig = estimator, estimator.forward
            self.bucket, self.max_frames, self.half = bucket, max_frames, half
            self.graphs, self.pool = {}, None
            if half is not None:
                estimator.to(dtype=half)
            patch_decoder_mask()
            estimator.forward = self.forward

        def _capture(self, B2, Tb, dtype, dev, has_r):
            z = lambda *s: torch.zeros(*s, device=dev, dtype=dtype)  # noqa: E731
            st = {"x": z(B2, 80, Tb), "mask": z(B2, 1, Tb), "mu": z(B2, 80, Tb), "t": z(B2), "spks": z(B2, 80),
                  "cond": z(B2, 80, Tb), "r": z(B2) if has_r else None}
            st["mask"][:, :, :1] = 1
            run = lambda: self.orig(x=st["x"], mask=st["mask"], mu=st["mu"], t=st["t"], spks=st["spks"], cond=st["cond"], r=st["r"])  # noqa: E731
            s = torch.cuda.Stream()
            s.wait_stream(torch.cuda.current_stream())
            with torch.cuda.stream(s):
                for _ in range(2):
                    run()
            torch.cuda.current_stream().wait_stream(s)
            g = torch.cuda.CUDAGraph()
            with torch.cuda.graph(g, pool=self.pool):
                st["out"] = run()
            if self.pool is None:
                self.pool = g.pool()
            st["g"] = g
            return st

        def forward(self, x, mask, mu, t, spks=None, cond=None, r=None):
            T = x.size(2)
            if not x.is_cuda or T > self.max_frames or spks is None or cond is None:
                if self.half is not None:  # weights are fp16 now: feed fp16
                    c = lambda v: v.to(self.half) if v is not None and v.is_floating_point() else v  # noqa: E731
                    return self.orig(x=c(x), mask=c(mask), mu=c(mu), t=c(t), spks=c(spks), cond=c(cond), r=c(r)).to(x.dtype)
                return self.orig(x=x, mask=mask, mu=mu, t=t, spks=spks, cond=cond, r=r)
            Tb = ((T + self.bucket - 1) // self.bucket) * self.bucket
            dt = self.half or x.dtype
            key = (x.size(0), Tb, dt, r is not None)
            st = self.graphs.get(key)
            if st is None:
                st = self._capture(x.size(0), Tb, dt, x.device, r is not None)
                self.graphs[key] = st
            for k, v in (("x", x), ("mask", mask), ("mu", mu), ("cond", cond)):
                buf = st[k]
                buf[:, :, :T].copy_(v)
                if T < Tb:
                    buf[:, :, T:].zero_()
            st["t"].copy_(t)
            st["spks"].copy_(spks)
            if r is not None:
                st["r"].copy_(r)
            st["g"].replay()
            out = st["out"][:, :, :T]
            return out.to(x.dtype) if out.dtype != x.dtype else out.clone()

    class Streamer:
        """Audio out of ONE generation: every N tokens s3gen runs on all tokens so far, the new tail goes out."""

        def __init__(self, model, max_cache=640, first=25, every=50, xfade_ms=30, hold_ms=80, n_steps=5):
            self.m = model
            self.first, self.every, self.n_steps = first, every, n_steps
            self.xf, self.hold = int(SR * xfade_ms / 1000), int(SR * hold_ms / 1000)
            self.g = FastT3(model.t3, max_cache=max_cache)
            self.ge = GraphEstimator(model.s3gen.flow.decoder.estimator)
            self._noise = None
            self._plen = 0
            dec = model.s3gen.flow.decoder
            orig_randn = torch.randn_like
            me = self

            def fwd(mu, mask, n_timesteps, temperature=1.0, spks=None, cond=None, noised_mels=None, meanflow=False):
                T = mu.size(2)
                fx = me._noise
                if fx is not None and fx.size(2) >= T:
                    z = fx[:, :, :T].to(mu.dtype)  # same noise for the same frame on every pass of a line
                else:
                    z = orig_randn(mu)
                t_span = torch.linspace(0, 1, n_timesteps + 1, device=mu.device, dtype=mu.dtype)
                if dec.t_scheduler == "cosine":
                    t_span = 1 - torch.cos(t_span * 0.5 * torch.pi)
                return dec.solve_euler(z, t_span=t_span, mu=mu, mask=mask, spks=spks, cond=cond), None
            dec.forward = fwd

        def _wav(self, toks, ref, first_pass):
            with torch.autocast("cuda", enabled=False):  # s3gen is launch-bound: autocast only adds kernels
                s3 = self.m.s3gen
                t = toks[toks < 6561].unsqueeze(0)
                if t.numel() == 0:
                    return None
                # upstream finalize=False is broken (mask keeps the trimmed frames): finalize, hold back ourselves
                mels = s3.flow_inference(t, ref_dict=ref, n_cfm_timesteps=self.n_steps, finalize=True).to(dtype=s3.dtype)
                st = torch.cuda.get_rng_state()  # keep T3's sampling stream untouched
                torch.manual_seed(1234)          # same HiFT source noise every pass
                wav, _ = s3.hift_inference(mels, None)
                torch.cuda.set_rng_state(st)
                wav[:, :len(s3.trim_fade)] *= s3.trim_fade
                return wav.squeeze(0).float().cpu().numpy()

        @torch.inference_mode()
        def run(self, text, exaggeration=0.5, cfg_weight=0.5, temperature=0.8, stream=True, on_audio=None):
            import numpy as np
            import torch.nn.functional as F
            from chatterbox.tts import T3Cond, punc_norm
            m = self.m
            c = m.conds.t3
            if float(c.emotion_adv[0, 0, 0]) != float(exaggeration):
                m.conds.t3 = T3Cond(speaker_emb=c.speaker_emb, cond_prompt_speech_tokens=c.cond_prompt_speech_tokens,
                                    emotion_adv=exaggeration * torch.ones(1, 1, 1)).to(device=m.device)
            tt = m.tokenizer.text_to_tokens(punc_norm(text)).to(m.device)
            if cfg_weight > 0.0:
                tt = torch.cat([tt, tt], dim=0)
            tt = F.pad(F.pad(tt, (1, 0), value=m.t3.hp.start_text_token), (0, 1), value=m.t3.hp.stop_text_token)
            gen = torch.Generator(device=m.device).manual_seed(_h(text) & 0x7FFFFFFF)
            ref = m.conds.gen
            self._plen = int(ref["prompt_feat"].shape[1])
            self._noise = torch.randn(1, 80, self._plen + 2 * self.g.max_cache + 64, device=m.device, generator=gen)
            st = {"emitted": 0, "tail": None, "next": self.first if stream else 10 ** 9, "n": 0}

            def emit(a):
                if a is not None and len(a):
                    on_audio(a)

            def push(toks, final):
                wav = self._wav(toks, ref, st["n"] == 0)
                st["n"] += 1
                if wav is None:
                    return
                limit = len(wav) if final else max(0, len(wav) - 3 * SAMP_PER_TOK - self.hold)
                e = st["emitted"]
                if not final and limit <= e + self.xf:
                    return
                seg = wav[e:limit]
                if st["tail"] is not None and len(seg) >= len(st["tail"]):
                    n = len(st["tail"])
                    w = np.linspace(0.0, 1.0, n, dtype=np.float32)
                    seg = seg.copy()
                    seg[:n] = st["tail"] * (1 - w) + seg[:n] * w
                if final:
                    emit(seg)
                    st["emitted"], st["tail"] = e + len(seg), None
                else:
                    keep = min(self.xf, len(seg))
                    emit(seg[:len(seg) - keep])
                    st["tail"] = seg[len(seg) - keep:].copy()
                    st["emitted"] = limit - keep

            def on_tokens(pred, done):
                if done:
                    if pred:
                        push(torch.cat(pred, dim=1)[0], True)
                elif len(pred) >= st["next"]:
                    push(torch.cat(pred, dim=1)[0], False)
                    st["next"] = len(pred) + self.every
            try:
                self.g.inference(t3_cond=m.conds.t3, text_tokens=tt, temperature=temperature, cfg_weight=cfg_weight,
                                 on_tokens=on_tokens)
            finally:
                self._noise = None
            return self.g.truncated

    return FastT3, GraphEstimator, Streamer


# ---------------------------------------------------------------------------------------------- the speaker
class SpeakerHD:
    def __init__(self, args, log, push=None):
        self.a = args
        self.log = log
        self.push = push
        self.stop = False
        self.ok = False          # HD or Piper can speak
        self.hd_ready = False
        self.hd_failed = ""
        self.lock = threading.Condition()
        self.items = []
        self.last_bg = 0.0
        self.np = None
        self.piper = None
        here = os.path.dirname(os.path.abspath(__file__))
        self.refs_dir = os.path.join(here, "voices", "hd_refs")
        self.tags = {}
        try:
            with open(os.path.join(here, "voices", "hd_tags.json"), encoding="utf-8") as f:
                self.tags = json.load(f).get("voices") or {}
        except Exception:
            self.tags = {}
        self.hd_dir = getattr(args, "hd_dir", "") or default_hd_dir()
        self.volume = _num(getattr(args, "voice_volume", 80), 0, 100, 80) / 100.0
        self.gap = _num(getattr(args, "chatter_gap", 20), 0, 600, 20)
        self.stale = _num(getattr(args, "stale_sec", 6), 1, 60, 6)
        self.stream_on = str(getattr(args, "hd_stream", "1")) not in ("0", "off", "false", "no")
        self.chatter_hd = str(getattr(args, "hd_chatter", "0")) in ("1", "on", "true", "yes")
        self.watermark = str(getattr(args, "hd_watermark", "1")) not in ("0", "off", "false", "no")
        self.temp = _num(getattr(args, "hd_temp", 0.8), 0.5, 1.0, 0.8)
        self.max_cache = int(_num(getattr(args, "hd_max_cache", 640), 384, 1500, 640))
        self.keep_voices = int(_num(getattr(args, "hd_voices_kept", 16), 1, 64, 16))
        self.emotion = parse_emotion(EMOTION_DEFAULT)
        self.emotion.update(parse_emotion(getattr(args, "hd_emotion", "")))
        self.metrics = {"said": 0, "dropped": 0, "first_ms": [], "rt": [], "fallback": 0, "truncated": 0}
        self.conds = collections.OrderedDict()   # voice id -> chatterbox Conditionals (last N voices)
        self.rt_est = 2.0                        # streamed audio sec per compute sec (measured, rolling)
        self.last_end = 0.0                      # when the last line finished playing
        # Piper covers until HD is warm (and for chatter): same args, its own folder
        try:
            from alifetalk_tts import Speaker
            sp = Speaker(args, log, push)
            self.piper = sp if sp.ok else None
        except Exception as e:
            log(f"voice: Piper stand-in off ({e})")
        self.ok = True  # HD loads in the background; speak() falls back to Piper (or silence) until then
        threading.Thread(target=self._load, daemon=True).start()

    # ------------------------------------------------------------------ setup (background thread)
    def _load(self):
        t0 = time.time()
        try:
            os.environ.setdefault("HF_HOME", os.path.join(self.hd_dir, "hf"))
            if os.path.isdir(os.path.join(self.hd_dir, "hf")):
                os.environ.setdefault("HF_HUB_OFFLINE", "1")
            import numpy as np
            import torch
            self.np, self.torch = np, torch
            if not torch.cuda.is_available():
                raise RuntimeError("no NVIDIA GPU / CUDA for PyTorch")
            import sounddevice  # noqa: F401  (gapless playback)
            from chatterbox.tts import ChatterboxTTS
            _, _, Streamer = build_fast(torch)
            m = ChatterboxTTS.from_pretrained(device="cuda")
            self.dtype = t3_dtype(torch)
            m.t3.to(dtype=self.dtype)
            self.m = m
            self.S = Streamer(m, max_cache=self.max_cache)
            # warm: graphs for the token step and the common flow lengths (first real line has no capture lag)
            self._use_voice(self._stand_in("warm", "m"), 0.5)
            for txt in ("Ready.", "Warming up the voice, a few more words so the next sizes are ready too, and then some."):
                self._gen(txt, 0.5, 0.5, lambda a: None)
            self.gpu = torch.cuda.get_device_name(0)
            vram = torch.cuda.max_memory_allocated() / 1e9
            self.shape_q = queue.Queue()
            threading.Thread(target=self._shape_loop, daemon=True).start()
            self._start_player()
            self.hd_ready = True
            threading.Thread(target=self._synth_loop, daemon=True).start()
            self.log(f"voice: HD voices ready (Chatterbox on {self.gpu}, {len(self.tags)} voices, warm "
                     f"{time.time() - t0:.0f} s, {vram:.1f} GB, stream {'on' if self.stream_on else 'off'})")
        except Exception as e:
            self.hd_failed = str(e)[:200]
            self.log(f"voice: HD voices off ({self.hd_failed})" + ("; Piper voices instead" if self.piper else ""))
            if self.piper is None:
                self.ok = False

    # ------------------------------------------------------------------ voices
    def _stand_in(self, uid, sex):
        pool = sorted(k for k, v in self.tags.items() if v.get("ok", 1) and (sex not in ("f", "m") or v.get("sex") == sex))
        if not pool:
            pool = sorted(self.tags) or ["1089"]
        return pool[_h(uid) % len(pool)]

    def _ref(self, vid):
        for ext in (".ogg", ".wav", ".flac"):
            p = os.path.join(self.refs_dir, str(vid) + ext)
            if os.path.exists(p):
                return p
        return None

    def _use_voice(self, vid, ex):
        vid = str(vid)
        c = self.conds.get(vid)
        if c is None:
            p = self._ref(vid)
            if p is None:
                raise FileNotFoundError(f"HD voice sample {vid} missing")
            self.m.prepare_conditionals(p, exaggeration=ex)
            c = self.m.conds
            self.conds[vid] = c
            while len(self.conds) > self.keep_voices:
                self.conds.popitem(last=False)
        else:
            self.conds.move_to_end(vid)
        self.m.conds = c

    def _gen(self, text, ex, cfg, on_audio, stream=True):
        torch = self.torch
        with torch.autocast("cuda", dtype=self.dtype):
            return self.S.run(text, exaggeration=ex, cfg_weight=cfg, temperature=self.temp, stream=stream, on_audio=on_audio)

    # ------------------------------------------------------------------ the game's request -> one line
    def speak(self, uid, text, kind="reply", vz=None, radio=False):
        if not text or text.strip() in ("", "..."):
            return False
        vz = vz if isinstance(vz, dict) else {}
        prio = PRIO.get(kind, 2)
        use_piper = (not self.hd_ready) or (prio >= BACKGROUND and not self.chatter_hd)
        if use_piper:
            if self.piper is None:
                return False
            if self.hd_ready and self._busy():
                self.metrics["dropped"] += 1  # never talk over an HD line with a chatter line
                return False
            return self.piper.speak(uid, text, kind=kind, vz=vz, radio=radio)
        hd = vz.get("hd") if isinstance(vz.get("hd"), dict) else {}
        vid = str(hd.get("id") or "")
        if not vid or vid not in self.tags or self._ref(vid) is None:
            vid = self._stand_in(uid, vz.get("sex"))
        mood = mood_of(kind, vz)
        ex, cfg = self.emotion.get(mood) or self.emotion.get("calm") or (0.5, 0.5)
        ex = _num(ex + _num(hd.get("ex"), -0.2, 0.2, 0.0), 0.25, 1.0, 0.5)
        item = {"uid": str(uid), "text": text, "kind": kind, "prio": prio, "radio": bool(radio or kind == "radio"),
                "vid": vid, "ex": ex, "cfg": cfg, "mood": mood, "vol": _num(vz.get("vol"), 0, 1, 1.0), "t": time.time()}
        if item["vol"] <= 0.02:
            return False
        with self.lock:
            now = time.time()
            if prio >= BACKGROUND:
                if now - self.last_bg < self.gap or any(i["prio"] >= BACKGROUND for i in self.items):
                    self.metrics["dropped"] += 1
                    return False
                self.last_bg = now
            self.items = [i for i in self.items if not (i["uid"] == item["uid"] and i["prio"] >= item["prio"])]
            self.items.append(item)
            self.items.sort(key=lambda i: (i["prio"], i["t"]))
            while len(self.items) > 6:
                self.items.pop()
                self.metrics["dropped"] += 1
            self.lock.notify_all()
        return True

    def _busy(self):
        with self.lock:
            return bool(self.items) or self.playing
    playing = False

    # ------------------------------------------------------------------ audio shaping (per chunk, state kept per line)
    def _shaper(self, it):
        np = self.np
        st = {"gain": None, "first": True, "zi": None}
        sos = None
        if it["radio"]:
            try:
                from scipy.signal import butter, sosfilt_zi
                sos = butter(4, [300, 3400], btype="bandpass", fs=SR, output="sos")
                st["zi"] = sosfilt_zi(sos) * 0.0
            except Exception:
                sos = None
        rng = np.random.default_rng(_h(it["text"]))

        def shape(x, last):
            x = np.asarray(x, dtype=np.float32)
            if self.watermark and len(x) > SR // 10:
                try:
                    x = np.asarray(self.m.watermarker.apply_watermark(x, sample_rate=SR), dtype=np.float32)
                except Exception:
                    pass
            if sos is not None:
                from scipy.signal import sosfilt
                x, st["zi"] = sosfilt(sos, x, zi=st["zi"])
                x = np.tanh(x.astype(np.float32) * 2.5) / np.tanh(2.5)
                x = x + rng.normal(0, 0.012, len(x)).astype(np.float32)
            if st["gain"] is None:  # loudness from the first chunk, kept for the whole line (no pumping)
                rms = float(np.sqrt(np.mean(x * x))) if len(x) else 0.0
                st["gain"] = min(4.0, max(0.25, 0.1 / rms)) if rms > 1e-5 else 1.0
            x = np.clip(x * st["gain"] * self.volume * it["vol"], -0.95, 0.95).astype(np.float32)
            k = min(len(x) // 2, int(SR * 0.015))
            if k > 0:
                ramp = np.linspace(0, 1, k, dtype=np.float32)
                if st["first"]:
                    x[:k] *= ramp
                if last:
                    x[-k:] *= ramp[::-1]
            st["first"] = False
            return x
        return shape

    # ------------------------------------------------------------------ player: one gapless output stream
    def _start_player(self):
        import sounddevice as sd
        self.pq = collections.deque()   # (array, item, is_first, is_last)
        self.cur = None                 # [array, pos, item, is_first, is_last]
        np = self.np

        def cb(outdata, frames, tinfo, status):
            out = outdata[:, 0]
            filled = 0
            while filled < frames:
                if self.cur is None:
                    if not self.pq:
                        break
                    a, it, first, last = self.pq.popleft()
                    self.cur = [a, 0, it, first, last]
                    if first and "start" not in it:
                        it["start"] = time.time() + filled / SR
                        threading.Thread(target=self._report, args=(it, True), daemon=True).start()
                a, pos, it, first, last = self.cur
                n = min(frames - filled, len(a) - pos)
                out[filled:filled + n] = a[pos:pos + n]
                filled += n
                self.cur[1] += n
                if self.cur[1] >= len(a):
                    if last:
                        it["played"] = True
                        self.last_end = time.time()
                    self.cur = None
            if filled < frames:
                out[filled:] = 0
            self.playing = self.cur is not None or bool(self.pq) or self.shaping > 0
        self.stream = sd.OutputStream(samplerate=SR, channels=1, dtype="float32", blocksize=1024, latency="low",
                                      callback=cb)
        self.stream.start()

    def _queue(self, a, it, first, last):
        self.pq.append((a, it, first, last))
        self.playing = True

    # shaping (watermark, radio filter, loudness) on its own thread: the GPU loop never waits for it
    shaping = 0

    def _enq(self, shape, raw, it, first, last):
        with self.lock:
            self.shaping += 1
        self.playing = True
        self.shape_q.put((shape, raw, it, first, last))

    def _shape_loop(self):
        while not self.stop:
            try:
                shape, raw, it, first, last = self.shape_q.get(timeout=0.5)
            except queue.Empty:
                continue
            try:
                self._queue(shape(raw, last), it, first, last)
            except Exception as e:
                self.log(f"voice: HD audio shaping failed: {e}")
            finally:
                with self.lock:
                    self.shaping -= 1

    # ------------------------------------------------------------------ synth loop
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
                self.metrics["dropped"] += 1
                continue
            try:
                self._say(it)
            except Exception as e:
                self.metrics["fallback"] += 1
                oom = "out of memory" in str(e).lower()
                self.log(f"voice: HD line failed ({'GPU memory full' if oom else e}); Piper says it")
                if oom:
                    try:
                        self.torch.cuda.empty_cache()
                    except Exception:
                        pass
                if self.piper is not None and not it.get("start"):
                    self.piper.speak(it["uid"], it["text"], kind=it["kind"], vz={"vol": it["vol"]}, radio=it["radio"])

    def _say(self, it):
        np = self.np
        while self.playing and not self.stop:  # one line at a time, 0.25 s apart
            time.sleep(0.02)
        wait = 0.25 - (time.time() - self.last_end)
        if wait > 0:
            time.sleep(wait)
        text = it["text"].replace("*kssht*", ", ").replace("*", "")
        self._use_voice(it["vid"], it["ex"])
        shape = self._shaper(it)
        parts = split_long(text)
        est_sec = max(1.0, len(text) / 14.0)
        # pre-buffer: on a GPU slower than real time, hold back enough audio that playback never runs dry
        # (bench Nov 28, 5070 Ti + gemma3:4b busy: 2x rt still had 1.3 s of gaps over 91 s -> a small pad below 3x)
        rt = max(0.2, self.rt_est)
        lead = 0.0 if rt >= 3.0 else min(est_sec, max(0.0, est_sec * (1.0 / rt - 1.0)) + 0.25)
        pend = {"buf": [], "sec": 0.0, "released": False, "first": True, "got": 0.0}
        t0 = time.time()

        def on_audio(a, last=False):
            pend["got"] += len(a) / SR
            pend["buf"].append(a)
            pend["sec"] += len(a) / SR
            if pend["released"] or pend["sec"] >= lead or last:
                if not pend["released"]:
                    pend["released"] = True
                    self.metrics["first_ms"] = (self.metrics["first_ms"] + [int((time.time() - t0) * 1000)])[-20:]
                for b in pend["buf"]:
                    self._enq(shape, b, it, pend["first"], False)
                    pend["first"] = False
                pend["buf"], pend["sec"] = [], 0.0
        stream = self.stream_on
        for i, p in enumerate(parts):
            trunc = self._gen(p, it["ex"], it["cfg"], on_audio, stream=stream)
            if trunc:
                self.metrics["truncated"] += 1
                self.log(f"voice: HD line hit the length cap ({self.max_cache}); raise hd_max_cache if lines get cut")
        # flush + end of line (fade-out on a short silence so the last chunk ends clean)
        tail = np.zeros(int(SR * 0.05), dtype=np.float32)
        pend["released"] = True
        for b in pend["buf"]:
            self._enq(shape, b, it, pend["first"], False)
            pend["first"] = False
        self._enq(shape, tail, it, pend["first"], True)
        took = time.time() - t0
        if took > 0 and pend["got"] > 0 and stream:
            self.rt_est = 0.7 * self.rt_est + 0.3 * (pend["got"] / took)
            self.metrics["rt"] = (self.metrics["rt"] + [round(pend["got"] / took, 2)])[-20:]
        with self.lock:
            it["total"] = pend["got"] + 0.25
        self._report(it, False)
        self.metrics["said"] += 1

    def _report(self, it, early):
        """Bubble news. early = the voice just started (length guessed from text, the bubble shows now);
        then once more with the real length when the line is fully made."""
        if self.push is None:
            return
        with self.lock:
            if "start" not in it:
                return
            if early:
                ms = it.get("total") or max(1.0, len(it["text"]) / 14.0)
            else:
                if "total" not in it or it.get("reported"):
                    return
                it["reported"] = True
                ms = it["total"]
        try:
            self.push("spoke", it["uid"], [str(int(it["start"] * 1000)), str(int(ms * 1000))])
        except Exception as e:
            self.log(f"voice: could not tell the game the line length: {e}")

    def status(self):
        return {"engine": "hd" if self.hd_ready else ("piper" if self.piper else "none"), "failed": self.hd_failed,
                "rt_est": round(self.rt_est, 2), **{k: v for k, v in self.metrics.items()}}

    def close(self):
        self.stop = True
        with self.lock:
            self.lock.notify_all()
        try:
            self.stream.stop()
            self.stream.close()
        except Exception:
            pass
        if self.piper is not None:
            self.piper.close()
