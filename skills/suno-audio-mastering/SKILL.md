---
name: suno-audio-mastering
description: Master Suno and other generated music tracks or batches. Use for stereo mastering, targeted bass and kick correction, stem-assisted mastering on an authorized SSH GPU, de-essing, and verified WAV and MP3 delivery. Use a separate workflow for MIDI transcription or vocal removal.
---

# Master generated music

1. Identify the requested source versions. Prefer the original WAV when the user has not selected a specific MP3. If desktop file access is blocked for iCloud Drive, copy only the selected files into the working directory using Finder. Use a dedicated job directory on the authorized GPU host and check for a usable CUDA environment before creating another one.
2. Measure integrated LUFS, true peak, loudness range, and duration. Read the `input_*` fields of FFmpeg's `loudnorm` analysis. Compare sub-bass, kick and bass overlap, lower mids, and the upper bands. These measurements guide edits. When listening is available, compare loud and quiet passages against the original at matched loudness.
3. Use a stereo chain when the balance already works. Separate stems with Demucs for independent bass, kick, vocal, or arrangement edits. Add only the difference between each edited stem and its original estimate to the source stereo mix. Preserve alignment, duration, and sample rate. Try small corrections first, such as a broad 0.5–1.5 dB bass adjustment or brief low-band ducking on kick hits.
4. For sharp consonants, try a de-esser on the vocal stem. For cymbal wash behind the singer, lower just the upper band of the drum stem during vocal phrases. Check consonants and cymbal tails in matched before/after excerpts. Avoid making a permanent broad high-frequency cut based on a single passage. If the artifact is baked into the vocal or stem leakage is severe, a different source or a targeted edit may be needed.
5. Set loudness by track and check consistency across a batch. Preserve room for transients. Export stereo PCM WAV 24-bit at the source sample rate and MP3 for review. Measure both final encodes, check durations and peaks, and report which checks were measured and which were done by listening.

## Run the stem-assisted pipeline

Use `ffmpeg`, NumPy, SoundFile, SciPy, plus CUDA PyTorch and Demucs v4 for separation. Run these scripts from the skill folder with explicit input, cache, and output directories. Wait for separation to finish before starting the renderer.

```bash
python scripts/separate.py input cache
python scripts/master.py input cache settings.json output --jobs 2
```

The first script caches synchronized `htdemucs_ft` stems using the source SHA-256. The renderer takes one entry per input basename including version suffixes, excluding the extension. Set `title`, a `target` in integrated LUFS, and optional `bass`, `drums`, `vocals`, `other`, and `mix` lists of `[frequency_hz, Q, gain_db]`. `duck` and `deharsh` cap low-band ducking and mix de-harshing in dB. `vocal_smoothing` independently caps `deess` and `cymbal_duck` in dB. Optional `vocal_band` and `cymbal_band` pairs in Hz override the defaults of 5.2–9.1 kHz and 6.6–11.5 kHz. Zero disables the corresponding treatment. Choose values per track.

```json
{
  "Song (2)": {
    "title": "Song",
    "target": -13.2,
    "bass": [[60, 0.9, 1.0]],
    "drums": [[80, 1.0, 0.6]],
    "duck": 0.7,
    "vocal_smoothing": {"deess": 2.0, "cymbal_duck": 1.5}
  }
}
```

The renderer caps estimated limiter drive at about 2 dB and checks actual peaks after export (WAV ≤ −1.5 dBTP, MP3 ≤ −1.0 dBTP). The achieved loudness can be lower than the request. Report actual results from `measurements.json`. For revisions, render into a separate directory and match playback loudness before comparing.
