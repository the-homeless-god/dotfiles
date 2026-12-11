"""Cache synchronized 4-stem estimates for edits to a stereo master."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import tempfile

import numpy as np
import soundfile as sf
import torch
from demucs.apply import apply_model
from demucs.pretrained import get_model


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('inputs', type=Path)
    parser.add_argument('cache', type=Path)
    args = parser.parse_args()
    args.cache.mkdir(parents=True, exist_ok=True)
    inputs = sorted(p for p in args.inputs.iterdir() if p.suffix.lower() in {'.mp3','.wav','.flac','.m4a','.aiff'} and p.is_file())
    if not inputs:
        parser.error('No audio files found')
    if len({p.stem for p in inputs}) != len(inputs):
        parser.error('Audio files must have unique stems')
    if not torch.cuda.is_available():
        parser.error('CUDA is unavailable')
    print(torch.cuda.get_device_name(0), flush=True)
    torch.set_num_threads(6)
    model = get_model('htdemucs_ft').to('cuda').eval()
    for path in inputs:
        output = args.cache / (path.stem + '.npz')
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        if output.exists():
            with np.load(output) as cached:
                if 'sha256' in cached and cached['sha256'].item() == digest:
                    print('Cached', path.name, flush=True)
                    continue
        print('Separating', path.name, flush=True)
        with tempfile.TemporaryDirectory() as work:
            wav = Path(work) / 'decoded.wav'
            subprocess.run(['ffmpeg','-nostdin','-v','error','-i',str(path),'-map','0:a:0','-ac','2','-ar',str(model.samplerate),'-c:a','pcm_f32le',str(wav)],check=True)
            x, sr = sf.read(wav, dtype='float32', always_2d=True)
        wav_tensor = torch.from_numpy(x.T.copy())
        center = wav_tensor.mean(0)
        mean, std = center.mean(), center.std().clamp_min(1e-8)
        with torch.inference_mode():
            estimates = apply_model(model, ((wav_tensor-mean)/std)[None], device='cuda', shifts=2, overlap=0.5, split=True)[0]
        stems = (estimates * std + mean).cpu().numpy().transpose(0, 2, 1)
        temp = output.with_suffix('.partial.npz')
        np.savez(temp, sr=sr, sha256=digest, **dict(zip(model.sources, stems)))
        temp.replace(output)
        print('Saved', output.name, flush=True)


if __name__ == '__main__':
    main()
