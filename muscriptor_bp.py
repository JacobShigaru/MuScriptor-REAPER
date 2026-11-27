"""Basic Pitch -> узкий TSV для MuScriptor: start, end, pitch, velocity.

Скрипт только считает ноты Basic Pitch и их амплитуды; сопоставление с нотами
MuScriptor и любые правки MIDI делает Lua-импортёр. Тем самым Basic Pitch не
может добавить новую ноту: он лишь отдаёт velocity для уже найденных нот.
"""
import argparse

from basic_pitch import ICASSP_2022_MODEL_PATH
from basic_pitch.inference import predict


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--audio', required=True)
    parser.add_argument('--out', required=True)
    args = parser.parse_args()

    _model_output, _midi, note_events = predict(args.audio, model_or_model_path=ICASSP_2022_MODEL_PATH)
    rows = []
    for event in note_events:
        start, end, pitch, amplitude = event[0], event[1], event[2], event[3]
        velocity = int(round(1 + max(0.0, min(1.0, float(amplitude))) * 126))
        rows.append((float(start), float(end), int(pitch), velocity))
    rows.sort(key=lambda row: (row[0], row[2]))

    with open(args.out, 'w', encoding='utf-8', newline='\n') as out:
        out.write('# basic-pitch note events: start end pitch velocity\n')
        for start, end, pitch, velocity in rows:
            out.write('%.6f\t%.6f\t%d\t%d\n' % (start, end, pitch, velocity))
    print('basic-pitch notes:', len(rows), flush=True)


if __name__ == '__main__':
    main()
