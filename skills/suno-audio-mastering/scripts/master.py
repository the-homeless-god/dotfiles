"""Render stereo masters using an original mix plus small, aligned stem edits."""
import argparse
import concurrent.futures
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np
import soundfile as sf
from scipy.ndimage import gaussian_filter1d
from scipy.signal import butter, resample_poly, sosfiltfilt
from math import gcd


def ffmpeg(*args, capture=False):
    return subprocess.run(['ffmpeg', '-nostdin', '-hide_banner', *map(str,args)], check=True,
                          stdout=subprocess.PIPE if capture else None,
                          stderr=subprocess.PIPE if capture else None)


def measure(path):
    log = ffmpeg('-nostats','-i',path,'-map','0:a:0','-af',
                 'loudnorm=I=-14:TP=-1.5:LRA=50:print_format=json','-f','null','-',capture=True).stderr.decode()
    m = json.loads(log[log.rfind('{'):log.rfind('}')+1])
    return {key: float(m[value]) for key, value in {'lufs':'input_i','true_peak':'input_tp','lra':'input_lra'}.items()}


def bell(x, rate, hz, q, db):
    # The forward/backward pass doubles the gain in dB at the bell center.
    a = 10 ** (db / 80)
    w = 2*np.pi*hz/rate
    alpha, c = np.sin(w)/(2*q), np.cos(w)
    coefs = [1+alpha*a, -2*c, 1-alpha*a, 1+alpha/a, -2*c, 1-alpha/a]
    return sosfiltfilt(np.array([coefs])/coefs[3], x, axis=0).astype(np.float32)


def eq(x, rate, settings):
    for hz, q, db in settings:
        x = bell(x, rate, hz, q, db)
    return x


def band(x, rate, hz, kind):
    return sosfiltfilt(butter(2,hz,btype=kind,fs=rate,output='sos'),x,axis=0).astype(np.float32)


def envelope(x, rate, cap, window_ms, threshold_q, floor_ratio):
    if not cap:
        return 0.0
    step = max(1, round(rate*window_ms/1000))
    power = np.square(x).mean(axis=1)
    count = len(power)//step
    rms = np.sqrt(power[:count*step].reshape(count,step).mean(axis=1))
    active = rms[rms > max(1e-5, float(np.max(rms))*floor_ratio)]
    if not len(active):
        return 0.0
    threshold = np.quantile(active,threshold_q)
    db = np.clip(10*np.log10(np.maximum(rms,1e-8)/threshold),0,cap)
    return (10**(-np.interp(np.arange(len(x)),(np.arange(count)+0.5)*step,db)/20)-1).astype(np.float32)[:,None]


def block_rms(x, step):
    padded = np.pad(x, ((0, (-len(x)) % step), (0, 0)))
    return np.sqrt(np.square(padded.reshape(-1, step, x.shape[1])).mean(axis=(1, 2)))


def vocal_control(vocals, rate, frequencies, step):
    body = block_rms(band(vocals, rate, [250, 4000], 'bandpass'), step)
    hiss = block_rms(band(vocals, rate, frequencies, 'bandpass'), step)
    level = np.hypot(body, hiss)
    reference = max(float(np.quantile(level, 0.90)), 1e-5)
    activity = np.clip((20*np.log10(np.maximum(level, 1e-8)/reference)+30)/14,0,1)
    return hiss, body, activity


def reduce_band(audio_band, step, reduction_db, smoothing):
    reduction = gaussian_filter1d(reduction_db, sigma=smoothing, mode='nearest')
    centers = (np.arange(len(reduction))+0.5)*step
    gain = 10**(-np.interp(np.arange(len(audio_band)), centers, reduction)/20)-1
    return audio_band * gain.astype(np.float32)[:, None]


def vocal_edits(stems, rate, options):
    step = round(rate * 0.010)
    if options.get('deess', 0) > 0:
        frequencies = options.get('vocal_band', [5200, 9100])
    else:
        frequencies = [5200, 9100]
    vocals = stems['vocals']
    hiss, body, activity = vocal_control(vocals, rate, frequencies, step)
    edits = []
    if options.get('deess', 0) > 0:
        # Use the ratio to vocal body so strong vowels do not trigger the cut.
        ratio_db = 20*np.log10((hiss+1e-7)/(body+1e-7))
        active_ratio = ratio_db[activity > 0.8]
        if len(active_ratio):
            threshold = np.clip(np.quantile(active_ratio, 0.78), -27., -9.)
            db = np.clip((ratio_db-threshold)*0.45,0,options['deess'])*activity
            edits.append(reduce_band(band(vocals, rate, frequencies, 'bandpass'), step, db, 1.05))
    if options.get('cymbal_duck', 0) > 0:
        cymbals = band(stems['drums'], rate, options.get('cymbal_band', [6600, 11500]), 'bandpass')
        cymbal_rms = block_rms(cymbals, step)
        reference = max(float(np.quantile(cymbal_rms, 0.78)), 1e-6)
        brightness = np.clip((20*np.log10(np.maximum(cymbal_rms, 1e-8)/reference)+9)/11, 0, 1)
        # Blend over several frames so articulation and cymbal tails remain natural.
        db = options['cymbal_duck'] * gaussian_filter1d(activity, sigma=2.8) * brightness
        edits.append(reduce_band(cymbals, step, db, 1.9))
    return edits


def render(path, cache, out, cfg):
    title = cfg['title']
    if not title or any(c in title for c in '/\\') or title in {'.','..'}:
        raise ValueError(f'Invalid output title: {title}')
    src = measure(path)
    with tempfile.TemporaryDirectory() as work:
        work = Path(work)
        decoded, pre = work/'decoded.wav',work/'premaster.wav'
        ffmpeg('-v','error','-i',path,'-map','0:a:0','-ac',2,'-c:a','pcm_f32le',decoded)
        x, rate = sf.read(decoded,dtype='float32',always_2d=True)
        with np.load(cache/(path.stem+'.npz')) as stems:
            if stems['sha256'].item() != hashlib.sha256(path.read_bytes()).hexdigest():
                raise ValueError(f'Stem cache does not match {path.name}')
            stem_rate = int(stems['sr'])
            delta = np.zeros_like(stems['bass'])
            for name in ('bass','drums','other','vocals'):
                stem = stems[name]
                changed = eq(stem,stem_rate,cfg.get(name,[]))
                if name == 'bass' and cfg.get('duck'):
                    trigger = band(stems['drums'],stem_rate,[48,110],'bandpass')
                    gain = envelope(trigger,stem_rate,cfg['duck'],25,0.74,0.04)
                    changed = changed + band(changed,stem_rate,115,'lowpass')*gain
                delta += changed-stem
            if cfg.get('vocal_smoothing'):
                for edit in vocal_edits(stems, stem_rate, cfg['vocal_smoothing']):
                    delta += edit
        common = gcd(rate,stem_rate)
        if rate != stem_rate:
            delta = resample_poly(delta,rate//common,stem_rate//common,axis=0)
        if abs(len(delta)-len(x))>8:
            raise ValueError(f'Stem duration mismatch on {path.name}')
        count = min(len(x),len(delta))
        y = x.copy()
        y[:count] += delta[:count]
        del x, delta
        y = eq(band(y,rate,22,'highpass'),rate,cfg.get('mix',[]))
        if cfg.get('deharsh'):
            harsh = band(y,rate,[5800,9900],'bandpass')
            y += harsh*envelope(harsh,rate,cfg['deharsh'],45,0.78,0.06)
        if not np.isfinite(y).all():
            raise ValueError(f'Non-finite samples in {path.name}')
        sf.write(pre,y,rate,subtype='FLOAT')
        pre_stats = measure(pre)
        ceiling = -1.75
        gain = min(cfg['target']-pre_stats['lufs'],ceiling+2.0-pre_stats['true_peak'])
        wav, mp3 = out/f'{title} — мастер.wav',out/f'{title} — мастер.mp3'
        tmp_wav, tmp_mp3 = work/'master.wav',work/'master.mp3'
        for attempt in range(3):
            chain = (f'volume={gain:.4f}dB,aresample=192000,alimiter=limit={10**(ceiling/20):.9f}'
                     f':attack=4:release=65:level=false:latency=true,aresample={rate}:osf=s32:output_sample_bits=24:dither_method=triangular')
            ffmpeg('-v','error','-y','-i',pre,'-af',chain,'-c:a','pcm_s24le','-metadata',f'title={title}',tmp_wav)
            ffmpeg('-v','error','-y','-i',tmp_wav,'-c:a','libmp3lame','-b:a','320k',tmp_mp3)
            wav_stats, mp3_stats = measure(tmp_wav),measure(tmp_mp3)
            excess = max(wav_stats['true_peak']+1.5,mp3_stats['true_peak']+1.0)
            if excess <= 0:
                break
            ceiling -= excess+0.12
            gain -= excess+0.12
        else:
            raise ValueError(f'Peak guard failed on {path.name}')
        info = sf.info(tmp_wav)
        if info.frames != len(y) or info.samplerate != rate or info.channels != 2 or info.subtype != 'PCM_24':
            raise ValueError(f'Unexpected WAV format or length on {path.name}: {info}')
        import shutil
        for source,destination in ((tmp_wav,wav),(tmp_mp3,mp3)):
            partial = destination.with_name(destination.name+'.partial')
            shutil.copyfile(source,partial)
            partial.replace(destination)
    report = {'source':path.name,'settings':cfg,'seconds':len(y)/rate,'sample_rate':rate,'input':src,'premaster':pre_stats,
              'wav':wav_stats,'mp3':mp3_stats,'gain_db':round(gain,2),'limiter_ceiling_db':round(ceiling,2),
              'estimated_max_drive_db':round(max(0,pre_stats['true_peak']+gain-ceiling),2)}
    print(json.dumps(report,ensure_ascii=False),flush=True)
    return report


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('inputs',type=Path)
    ap.add_argument('cache',type=Path)
    ap.add_argument('settings',type=Path)
    ap.add_argument('output',type=Path)
    ap.add_argument('--jobs',type=int,default=2)
    a = ap.parse_args()
    if a.jobs<1:
        ap.error('--jobs must be positive')
    a.output.mkdir(parents=True,exist_ok=True)
    settings = json.loads(a.settings.read_text())
    paths = {p.stem:p for p in a.inputs.iterdir() if p.suffix.lower() in {'.mp3','.wav','.flac','.m4a','.aiff'} and p.is_file()}
    if not settings or set(settings)-set(paths):
        ap.error('Settings are empty or reference missing inputs')
    if len({v['title'] for v in settings.values()})!=len(settings):
        ap.error('Each track must have a unique output title')
    with concurrent.futures.ThreadPoolExecutor(a.jobs) as pool:
        futures = [pool.submit(render,paths[name],a.cache,a.output,cfg) for name,cfg in settings.items()]
        report = [future.result() for future in futures]
    (a.output/'measurements.json').write_text(json.dumps(report,ensure_ascii=False,indent=2)+'\n')


if __name__ == '__main__':
    main()
