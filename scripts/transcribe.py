# /// script
# requires-python = ">=3.12,<3.13"
# dependencies = ["torch==2.15.0", "transformers==5.26.0", "accelerate==1.16.0", "huggingface_hub==2.6.0"]
# ///
"""Transcribe a Hinglish recording to Roman-script Hinglish, locally, on the Mac GPU.

Usage: uv run --script transcribe.py <audio or video file> [output dir]

Model: Oriserve/Whisper-Hindi2Hinglish-Apex (fine-tuned whisper-large-v3-turbo that
writes Hindi speech in Roman script). Run with language "en", as its model card says.

Writes into <output dir>/raw/:
  <name>.apex.txt   cleaned text, one line per piece with its start time (repeat loops collapsed)
  <name>.apex.srt   the same pieces as subtitles
  <name>.apex.raw.txt  untouched model output, for checking the cleanup
and <output dir>/<name> - transcript.md: header, timestamped paragraphs, your own term fixes.
Prints the transcript .md path on the last line.
"""
import os, re, subprocess, sys, time
from pathlib import Path

MODEL_ID = "Oriserve/Whisper-Hindi2Hinglish-Apex"
MODEL_DIR = Path.home() / ".cache" / "hinglish-asr" / "Whisper-Hindi2Hinglish-Apex"


def ensure_model():
    if (MODEL_DIR / "model.safetensors").exists():
        os.environ["HF_HUB_OFFLINE"] = "1"  # model is local: no network needed
    else:
        from huggingface_hub import snapshot_download
        print(f"downloading {MODEL_ID} (about 1.6 GB, first run only)", file=sys.stderr)
        snapshot_download(MODEL_ID, local_dir=str(MODEL_DIR),
                          allow_patterns=["*.json", "*.txt", "*.safetensors"])


def collapse_repeats(text):
    """Whisper loops on silence ('Thik hai. Thik hai. ...', 'niyam niyam ...').
    Keep one copy of any 1-4 word group that repeats 3 or more times in a row."""
    pat = re.compile(r"((?:\b[\w']+\b[\s.,!?]*){1,4}?)(?:\1){2,}", re.IGNORECASE)
    text = text.strip() + " "   # so the last copy looks like the others
    prev = None
    while prev != text:
        prev, text = text, pat.sub(r"\1", text)
    return text.strip()


SR = 16000
MAX_PIECE = 28.0  # seconds; the model's window is 30 s


def load_audio(src):
    import numpy as np
    pcm = subprocess.run(["ffmpeg", "-loglevel", "error", "-i", str(src), "-ar", str(SR),
                          "-ac", "1", "-f", "f32le", "-"], check=True, capture_output=True).stdout
    return np.frombuffer(pcm, dtype=np.float32).copy()


def cut_points(src, total):
    """Cut at pauses so no piece is longer than MAX_PIECE. The fine-tuned model
    gives no timestamps, so these cuts are the timestamps."""
    log = subprocess.run(["ffmpeg", "-hide_banner", "-i", str(src), "-af",
                          "silencedetect=noise=-35dB:d=0.3", "-f", "null", "-"],
                         capture_output=True, text=True).stderr
    starts = [float(x) for x in re.findall(r"silence_start: ([\d.]+)", log)]
    ends = [float(x) for x in re.findall(r"silence_end: ([\d.]+)", log)]
    mids = sorted((s + e) / 2 for s, e in zip(starts, ends))
    cuts, pos, hard = [0.0], 0.0, 0
    while total - pos > MAX_PIECE:
        options = [m for m in mids if pos + 5 < m <= pos + MAX_PIECE]
        if not options:
            hard += 1
        pos = options[-1] if options else pos + MAX_PIECE
        cuts.append(pos)
    cuts.append(total)
    return cuts, hard


TERMS_FILE = Path(os.environ.get("CALLTAPE_TERMS", Path.home() / ".config/calltape/terms.txt")).expanduser()


def load_terms(path=TERMS_FILE):
    """Your own names and terms, one per line: "heard = right". Whole words, any case."""
    if not path.exists():
        return []
    pairs = (l.split("=", 1) for l in path.read_text().splitlines() if "=" in l and not l.startswith("#"))
    return [(a.strip(), b.strip()) for a, b in pairs if a.strip()]


def fix_terms(t, terms):
    for heard, right in terms:
        t = re.sub(rf"(?<!\w){re.escape(heard)}(?!\w)", lambda _: right, t, flags=re.IGNORECASE)
    return t


def ts(sec):
    sec = max(0.0, float(sec or 0))
    h, r = divmod(int(sec * 1000), 3600_000)
    m, r = divmod(r, 60_000)
    s, ms = divmod(r, 1000)
    return f"{h:02}:{m:02}:{s:02},{ms:03}"


def main():
    if len(sys.argv) < 2:
        sys.exit("usage: transcribe.py <audio file> [output dir]")
    src = Path(sys.argv[1]).expanduser().resolve()
    if not src.exists():
        sys.exit(f"no such file: {src}")
    out_dir = Path(sys.argv[2]).expanduser().resolve() if len(sys.argv) > 2 else src.parent
    raw = out_dir / "raw"
    raw.mkdir(parents=True, exist_ok=True)
    name = src.stem

    ensure_model()
    import torch
    from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor, pipeline

    audio = load_audio(src)
    total = len(audio) / SR
    cuts, hard = cut_points(src, total)
    pieces = [(a, b) for a, b in zip(cuts[:-1], cuts[1:]) if b - a > 0.2]

    dev = "mps" if torch.backends.mps.is_available() else "cpu"
    dtype = torch.float16 if dev == "mps" else torch.float32
    t0 = time.time()
    model = AutoModelForSpeechSeq2Seq.from_pretrained(
        str(MODEL_DIR), torch_dtype=dtype, low_cpu_mem_usage=True).to(dev)
    proc = AutoProcessor.from_pretrained(str(MODEL_DIR))
    pipe = pipeline("automatic-speech-recognition", model=model,
                    tokenizer=proc.tokenizer, feature_extractor=proc.feature_extractor,
                    torch_dtype=dtype, device=dev)
    inputs = [{"raw": audio[int(a * SR):int(b * SR)], "sampling_rate": SR} for a, b in pieces]
    results = pipe(inputs, batch_size=8,
                   generate_kwargs={"task": "transcribe", "language": "en"})
    took = time.time() - t0

    terms = load_terms()
    raw_lines, lines, srt, paras, last = [], [], [], [], None
    for (a, b), r in zip(pieces, results):
        raw_lines.append(f"[{ts(a)}] {r['text'].strip()}")
        t = collapse_repeats(r["text"])
        if not t or t.lower() == "nan" or t == last:  # silence comes back as "nan"
            continue
        last = t
        lines.append(f"[{ts(a)[:8]}] {t}")
        paras.append(f"**[{ts(a)[:8]}]** {fix_terms(t, terms)}")
        srt.append(f"{len(srt) + 1}\n{ts(a)} --> {ts(b)}\n{t}\n")
    (raw / f"{name}.apex.raw.txt").write_text("\n".join(raw_lines) + "\n")
    (raw / f"{name}.apex.txt").write_text("\n".join(lines) + "\n")
    (raw / f"{name}.apex.srt").write_text("\n".join(srt))
    mins, secs = divmod(int(round(total)), 60)
    md = out_dir / f"{name} - transcript.md"
    if md.exists():  # never overwrite a transcript you may have edited
        md = out_dir / f"{name} - transcript ({time.strftime('%Y%m%d-%H%M%S')}).md"
    md.write_text(
        f"# {name} (transcript)\n\n"
        f"Source: `{src.name}` ({mins} min {secs} s)\n"
        f"Method: local, {MODEL_ID} on the Mac GPU. Nothing uploaded. Raw model output is in `raw/`.\n"
        f"No speaker labels. Check names and numbers against the recording.\n\n---\n\n"
        + "\n\n".join(paras) + "\n\n[End of speech.]\n")
    print(f"device={dev} took={took:.0f}s pieces={len(pieces)} hard_cuts={hard} lines={len(lines)}",
          file=sys.stderr)
    if hard:
        print(f"note: {hard} cut(s) fell mid-speech (no pause found); check words at those stamps",
              file=sys.stderr)
    print(md)


if __name__ == "__main__":
    main()
