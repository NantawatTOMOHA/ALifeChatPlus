"""HD voices install check (run by alifeai_job.ps1 voice_install_hd, in the HD venv, with HF_HOME set).
  fetch  <hd_dir>            download the Chatterbox model files (resumes; Hugging Face cache in <hd_dir>/hf)
  smoke  <hd_dir> <refs_dir> load on the GPU, say one line in a real voice, save <hd_dir>/sample.wav, print speed
  bench  <hd_dir> <refs_dir> [out.txt]  testers (PLAN-VOICE-HD H10): 4 voices x 4 lines, streamed like in game:
         first sound, speed, playback gaps, video memory; again while Ollama is busy if it runs. Plain text report.
Prints OK ... on success, else the reason on the last line."""
import os
import sys
import time

FILES = ["ve.safetensors", "t3_cfg.safetensors", "s3gen.safetensors", "tokenizer.json", "conds.pt"]
REPO = "ResembleAI/chatterbox"


def fetch(hd_dir):
    from huggingface_hub import hf_hub_download
    for f in FILES:
        for attempt in range(3):
            try:
                hf_hub_download(repo_id=REPO, filename=f)
                break
            except Exception as e:
                if attempt == 2:
                    print("could not download " + f + ": " + str(e)[:160])
                    return 1
                time.sleep(3)
        print("got " + f, flush=True)
    print("OK model")
    return 0


def smoke(hd_dir, refs):
    os.environ["HF_HUB_OFFLINE"] = "1"
    import numpy as np
    import soundfile as sf
    import torch
    if not torch.cuda.is_available():
        print("PyTorch can't use the graphics card (CUDA). Update the NVIDIA driver, then Retry.")
        return 1
    here = os.path.dirname(os.path.abspath(__file__))
    sys.path.insert(0, here)
    import alifetalk_tts_hd as H
    from chatterbox.tts import ChatterboxTTS
    t0 = time.time()
    m = ChatterboxTTS.from_pretrained(device="cuda")
    m.t3.to(dtype=H.t3_dtype(torch))
    _, _, Streamer = H.build_fast(torch)
    S = Streamer(m)
    ref = os.path.join(refs, "1089.ogg")
    m.prepare_conditionals(ref, exaggeration=0.5)
    out = []
    with torch.autocast("cuda", dtype=H.t3_dtype(torch)):
        S.run("Warming up.", on_audio=lambda a: None)
        t1 = time.time()
        S.run("Hey. You made it. Come on in, there's coffee on, and nobody's shot at me all day.", on_audio=out.append)
        dt = time.time() - t1
    y = np.concatenate(out) if out else np.zeros(1, np.float32)
    y = y * (0.1 / (float(np.sqrt(np.mean(y * y))) or 1e-6))
    sf.write(os.path.join(hd_dir, "sample.wav"), np.clip(y, -0.95, 0.95), 24000, subtype="PCM_16")
    sec = len(y) / 24000
    print(f"OK {torch.cuda.get_device_name(0)} | load {t1 - t0:.0f} s | {sec / dt:.1f}x real time | "
          f"{torch.cuda.max_memory_allocated() / 1e9:.1f} GB")
    return 0


BENCH_LINES = [
    ("We should be fine here for the night. The doors are locked and there's food in the back.", 0.5, 0.5),
    ("Get away from me! I said get back, right now, or I swear you'll regret it!", 0.75, 0.45),
    ("Yeah. Fine.", 0.5, 0.5),
    ("Listen to me. We go in at first light, two of us on the back door, one on the roof. Nobody fires unless they "
     "fire first, and if it goes wrong, you run for the truck and you don't look back.", 0.6, 0.5),
]


def bench(hd_dir, refs, out_path=None):
    os.environ["HF_HUB_OFFLINE"] = "1"
    import json
    import platform
    import threading
    import urllib.request
    import torch
    here = os.path.dirname(os.path.abspath(__file__))
    sys.path.insert(0, here)
    import alifetalk_tts_hd as H
    from chatterbox.tts import ChatterboxTTS
    rep = []

    def say(line):
        print(line, flush=True)
        rep.append(line)
    props = torch.cuda.get_device_properties(0)
    say(f"A-Life HD voice bench | {torch.cuda.get_device_name(0)} {props.total_memory / 1e9:.1f} GB | "
        f"torch {torch.__version__} | python {platform.python_version()} | {platform.processor() or platform.machine()}")
    t0 = time.time()
    m = ChatterboxTTS.from_pretrained(device="cuda")
    dt = H.t3_dtype(torch)
    m.t3.to(dtype=dt)
    _, _, Streamer = H.build_fast(torch)
    S = Streamer(m)
    m.prepare_conditionals(os.path.join(refs, "1089.ogg"), exaggeration=0.5)
    with torch.autocast("cuda", dtype=dt):
        S.run("Warming up the voice, a few more words so the next sizes are ready too, and then some.", on_audio=lambda a: None)
    say(f"load + warm {time.time() - t0:.0f} s, T3 {str(dt).replace('torch.', '')}")

    def one_pass(tag):
        firsts, gaps, aud, comp = [], 0.0, 0.0, 0.0
        for vid in ("1089", "2300", "1284", "4446"):
            m.prepare_conditionals(os.path.join(refs, vid + ".ogg"), exaggeration=0.5)
            for text, ex, cfg in BENCH_LINES:
                ready, lens = [], []
                t1 = time.time()

                def on_audio(a):
                    ready.append(time.time() - t1)
                    lens.append(len(a) / 24000)
                with torch.autocast("cuda", dtype=dt):
                    S.run(text, exaggeration=ex, cfg_weight=cfg, on_audio=on_audio)
                took = time.time() - t1
                if not ready:
                    continue
                play = ready[0]
                for r, ln in zip(ready, lens):
                    if r > play:
                        gaps += r - play
                        play = r
                    play += ln
                firsts.append(ready[0])
                aud += sum(lens)
                comp += took
        firsts.sort()
        say(f"{tag}: first sound median {firsts[len(firsts) // 2]:.2f} s, worst {firsts[-1]:.2f} s | "
            f"{aud / comp:.2f}x real time | gaps if played at once {gaps:.1f} s over {aud:.0f} s of speech | "
            f"peak {torch.cuda.max_memory_allocated() / 1e9:.1f} GB")
    torch.cuda.reset_peak_memory_stats()
    one_pass("alone")
    # with the AI busy on the same card (Ollama), if it's running
    model = None
    try:
        tags = json.loads(urllib.request.urlopen("http://127.0.0.1:11434/api/ps", timeout=2).read()).get("models") or []
        model = tags[0]["name"] if tags else None
        if model is None:
            lst = json.loads(urllib.request.urlopen("http://127.0.0.1:11434/api/tags", timeout=2).read()).get("models") or []
            model = lst[0]["name"] if lst else None
    except Exception:
        model = None
    if model:
        stop = threading.Event()
        stat = {"tok": 0, "s": 0.0}

        def busy():
            body = json.dumps({"model": model, "prompt": "Describe a ruined Kentucky town in 1993, in detail.", "stream": False,
                               "keep_alive": "5m", "options": {"num_predict": 120}}).encode()
            while not stop.is_set():
                try:
                    j = json.loads(urllib.request.urlopen(urllib.request.Request(
                        "http://127.0.0.1:11434/api/generate", body, {"Content-Type": "application/json"}), timeout=120).read())
                    stat["tok"] += j.get("eval_count", 0)
                    stat["s"] += j.get("eval_duration", 0) / 1e9
                except Exception:
                    time.sleep(2)
        th = threading.Thread(target=busy, daemon=True)
        th.start()
        time.sleep(10)
        one_pass(f"with AI busy ({model})")
        stop.set()
        if stat["s"]:
            say(f"AI while sharing: {stat['tok'] / stat['s']:.0f} tokens/s")
    else:
        say("Ollama not running: skipped the 'AI busy' pass")
    if out_path:
        with open(out_path, "w", encoding="utf-8") as f:
            f.write("\n".join(rep) + "\n")
    print("OK bench")
    return 0


if __name__ == "__main__":
    try:
        if sys.argv[1] == "fetch":
            sys.exit(fetch(sys.argv[2]))
        if sys.argv[1] == "bench":
            sys.exit(bench(sys.argv[2], sys.argv[3], sys.argv[4] if len(sys.argv) > 4 else None))
        sys.exit(smoke(sys.argv[2], sys.argv[3]))
    except Exception as e:
        print(("GPU memory full: close other programs or the AI model, then Retry" if "out of memory" in str(e).lower()
               else "HD check failed: " + str(e).replace("\n", " ")[:200]))
        sys.exit(1)
