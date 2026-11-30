"""A-Life NPC Overhaul: NPC voices - one sample line (the AI tab's "Play a sample", run by alifeai_job.ps1).
Usage: python -I alifetalk_voice_sample.py <voice_dir> <volume 0-100>
"""
import os
import random
import sys
import time
import types

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import alifetalk_tts as T  # noqa: E402

LINES = ["This is how I sound. Can you hear me all right?", "Keep your voice down. They can hear us, you know.",
         "Hey. You look like you could use a hand.", "Don't come any closer. I mean it."]


def main():
    vdir = sys.argv[1] if len(sys.argv) > 1 else ""
    vol = int(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2].isdigit() else 80
    a = types.SimpleNamespace(voice_dir=vdir, tts_threads=1, voice_volume=vol, chatter_gap=0, stale_sec=60)
    sp = T.Speaker(a, print)
    if not sp.ok:
        print("FAILED")
        sys.exit(1)
    ok = [int(k) for k, v in sp.tags.items() if v.get("ok", 1)] or list(range(sp.n_speakers))
    sp.speak("sample", random.choice(LINES), "reply", {"id": random.choice(ok)})
    t0 = time.time()
    while time.time() - t0 < 15 and (sp.items or sp.play_q or sp.metrics["said"] == 0):
        time.sleep(0.2)
    print("OK")


if __name__ == "__main__":
    main()
