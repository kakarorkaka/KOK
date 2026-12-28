"""Summarize local dictation events or score a fixed bilingual ASR sample set."""
import argparse
import json
import math
from pathlib import Path
import unicodedata


def normalized(text):
    return ''.join(c for c in unicodedata.normalize('NFKC', text).casefold() if c.isalnum())


def score(samples, records):
    by_id = {}
    for record in records:
        key = record['id']
        if key in by_id:
            raise ValueError('duplicate sample id')
        by_id[key] = normalized(record['rawTranscript'])
    expected = {sample['id'] for sample in samples}
    if len(expected) != len(samples) or not samples or set(by_id) != expected:
        raise ValueError('sample ids must exactly match the reference set')
    correct = terms = prefixes = 0
    for sample in samples:
        text = by_id[sample['id']]
        prefixes += text.startswith(normalized(sample['prefix']))
        terms += len(sample['terms'])
        correct += sum(normalized(term) in text for term in sample['terms'])
    return {'prefix_matches': prefixes, 'samples': len(samples),
            'term_matches': correct, 'terms': terms}


def latency(records):
    summary = {}
    for field in ('hudRequestLatency', 'recorderReadyLatency', 'finishFeedbackLatency',
                  'sttLatency', 'totalLatency'):
        values = sorted(r[field] * 1000 for r in records if r.get(field) is not None)
        if not values:
            continue
        if not all(math.isfinite(x) and x >= 0 for x in values):
            raise ValueError('invalid duration')
        summary[field] = {'n': len(values), **{
            f'p{p}_ms': round(values[math.ceil(len(values) * p / 100) - 1], 1) for p in (50, 95)
        }}
    return summary


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('jsonl', type=Path)
    parser.add_argument('--samples', type=Path, help='Score rawTranscript against the named sample set')
    args = parser.parse_args()
    try:
        with args.jsonl.open(encoding='utf-8') as source:
            records = [json.loads(line) for line in source if line.strip()]
        result = latency(records)
        if args.samples:
            samples = json.loads(args.samples.read_text(encoding='utf-8'))
            result['recognition'] = score(samples, records)
        if not result:
            parser.error('No usable data')
        print(json.dumps(result, indent=2))
    except (KeyError, TypeError, ValueError, OSError) as error:
        parser.error(str(error))
