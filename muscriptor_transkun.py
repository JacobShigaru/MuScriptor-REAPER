"""Optional Transkun V2 runner/exporter for MuScriptor. No REAPER or MIDI edits.
Run inside a uv environment containing transkun; writes an atomic TSV sidecar.
"""
import argparse
import bisect
from collections import defaultdict, deque
import os
from pathlib import Path
import struct

def transcribe_wav(audio_path, midi_path, device):
    # Transkun 2.0.1 CLI assumes MP3. Use its official model API for WAV.
    from importlib.resources import files
    import moduleconf
    import torch
    import soxr
    import soundfile as sf
    from transkun.Data import writeMidi
    base = files('transkun').joinpath('pretrained')
    conf = moduleconf.parseFromFile(str(base.joinpath('2.0.conf')))
    entry = conf['Model']
    model = entry.module.TransKun(conf=entry.config).to(device)
    checkpoint = torch.load(str(base.joinpath('2.0.pt')), map_location=device, weights_only=True)
    state = checkpoint.get('best_state_dict', checkpoint.get('state_dict'))
    if state is None:
        raise ValueError('Unsupported Transkun V2 checkpoint')
    model.load_state_dict(state, strict=False)
    model.eval()
    audio, rate = sf.read(audio_path, dtype='float32', always_2d=True)
    if rate != model.fs:
        audio = soxr.resample(audio, rate, model.fs)
    with torch.inference_mode():
        notes = model.transcribe(torch.from_numpy(audio).to(device), discardSecondHalf=False)
    writeMidi(notes).write(midi_path)



def vlq(data, pos):
    value = 0
    for _ in range(4):
        byte = data[pos]
        pos += 1
        value = (value << 7) | (byte & 127)
        if byte < 128:
            return value, pos
    raise ValueError('Invalid MIDI VLQ')


def extract(path):
    data = Path(path).read_bytes()
    if data[:4] != b'MThd':
        raise ValueError('Not a MIDI file')
    length, fmt, count, division = struct.unpack('>IHHH', data[4:14])
    if division & 0x8000 or fmt == 2:
        raise ValueError('Unsupported SMPTE/format-2 MIDI')
    pos = 8 + length
    events, tempos = [], [(0, 500000)]
    for track in range(count):
        if data[pos:pos+4] != b'MTrk':
            raise ValueError('Missing track')
        size = int.from_bytes(data[pos+4:pos+8], 'big')
        chunk = data[pos+8:pos+8+size]
        pos += 8 + size
        p, tick, status = 0, 0, None
        while p < len(chunk):
            delta, p = vlq(chunk, p)
            tick += delta
            byte = chunk[p]
            if byte & 128:
                status = byte
                p += 1
            elif status is None:
                raise ValueError('Invalid running status')
            if status == 255:
                kind = chunk[p]
                p += 1
                n, p = vlq(chunk, p)
                payload = chunk[p:p+n]
                p += n
                if kind == 81 and n == 3:
                    tempos.append((tick, int.from_bytes(payload, 'big')))
                status = None
            elif status in (240, 247):
                n, p = vlq(chunk, p)
                p += n
                status = None
            elif 128 <= status < 240:
                n = 1 if status >> 4 in (12, 13) else 2
                values = chunk[p:p+n]
                p += n
                events.append((tick, track, status, values))
            else:
                raise ValueError('Unsupported MIDI event')
    tempo_map = dict(tempos)
    ticks = sorted(tempo_map)
    elapsed, seconds = 0.0, []
    prev_tick, prev_tempo = 0, 500000
    for tick in ticks:
        elapsed += (tick-prev_tick) * prev_tempo / division / 1000000
        seconds.append(elapsed)
        prev_tick, prev_tempo = tick, tempo_map[tick]

    def time(tick):
        idx = bisect.bisect_right(ticks, tick)-1
        return seconds[idx] + (tick-ticks[idx])*tempo_map[ticks[idx]]/division/1000000

    notes, pedals = [], []
    opened = defaultdict(deque)
    for tick, track, status, values in sorted(events, key=lambda e: (e[0], e[1])):
        kind, channel = status >> 4, status & 15
        if kind in (8, 9):
            pitch, velocity = values
            key = track, channel, pitch
            if kind == 9 and velocity:
                opened[key].append((tick, velocity))
            elif opened[key]:
                start, vel = opened[key].popleft()
                if tick > start:
                    notes.append((time(start), time(tick), pitch, vel))
        elif kind == 11 and values[0] in (64, 67):
            pedals.append((time(tick), values[0], values[1]))
    return sorted(notes), sorted(set(pedals))


def export(midi, sidecar):
    notes, pedals = extract(midi)
    if not notes:
        raise ValueError('Transkun MIDI contains no complete notes')
    temp = str(sidecar) + '.tmp'
    with open(temp, 'w', encoding='utf-8', newline='\n') as out:
        out.write('# MuScriptor Transkun V2 reference, seconds\n')
        for start, end, pitch, velocity in notes:
            out.write(f'N\t{start:.9f}\t{end:.9f}\t{pitch}\t{velocity}\n')
        for time, cc, value in pedals:
            out.write(f'P\t{time:.9f}\t{cc}\t{value}\n')
    os.replace(temp, sidecar)
    print(f'Transkun reference: {len(notes)} notes, {len(pedals)} CC64 events', flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('audio')
    parser.add_argument('midi')
    parser.add_argument('sidecar')
    parser.add_argument('--device', choices=['cpu', 'cuda'], default='cpu')
    parser.add_argument('--export-only', action='store_true')
    args = parser.parse_args()
    Path(args.sidecar).unlink(missing_ok=True)
    if not args.export_only:
        transcribe_wav(args.audio, args.midi, args.device)
    export(args.midi, args.sidecar)


if __name__ == '__main__':
    main()
