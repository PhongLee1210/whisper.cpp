#!/usr/bin/env python3
"""Compare a live-caption hypothesis transcript against reference text.

Usage:
    python3 scripts/compare-transcript.py hyp.jsonl ref.txt

hyp.jsonl holds one JSON object per line, e.g.:
    {"t": 12.34, "d": 2.1, "ch": "them", "text": "..."}
Blank or invalid lines are skipped.

ref.txt is plain reference text; newlines are allowed.

Both sides are normalized the same way: lowercase, replace every character
that is not a letter, digit, apostrophe or space with a space, then split on
whitespace.

Output (plain text, one metric per line):
    coverage: NN.N% (matched M / R ref words)
    duplicated_4grams: N            followed by up to 5 examples, indented
    out_of_order: N
    missing_spans:                  followed by up to 5 spans, indented

Python 3 standard library only.
"""

import difflib
import json
import re
import sys

# Characters kept during normalization, after lowercasing: letters, digits,
# apostrophes, spaces. Everything else becomes a space.
_JUNK = re.compile(r"[^a-z0-9' ]")

MAX_EXAMPLES = 5          # duplicated 4-grams / missing spans to list
SPAN_PREVIEW_WORDS = 12   # words shown per missing span


def normalize_words(text):
    """Lowercase, turn junk characters into spaces, split on whitespace."""
    return _JUNK.sub(" ", text.lower()).split()


def load_segments(path):
    """Parse hyp.jsonl into a list of (t, words) pairs, in file order.

    A line is kept only if it is a JSON object with a string "text" and a
    numeric "t". Blank lines and anything else are skipped.
    """
    segments = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except ValueError:
                continue
            if not isinstance(obj, dict):
                continue
            text = obj.get("text")
            start = obj.get("t")
            if not isinstance(text, str):
                continue
            if isinstance(start, bool) or not isinstance(start, (int, float)):
                continue
            segments.append((float(start), normalize_words(text)))
    return segments


def count_4grams(words):
    """Map each distinct 4-gram (tuple of 4 words) to its occurrence count."""
    counts = {}
    for i in range(len(words) - 3):
        gram = tuple(words[i:i + 4])
        counts[gram] = counts.get(gram, 0) + 1
    return counts


def duplicated_4grams(hyp_words, ref_words):
    """Distinct 4-grams occurring 2+ times in hyp but at most once in ref."""
    hyp_counts = count_4grams(hyp_words)
    ref_counts = count_4grams(ref_words)
    return [
        gram
        for gram, count in hyp_counts.items()
        if count >= 2 and ref_counts.get(gram, 0) <= 1
    ]


def span_timestamp(hyp_index, word_times, last_t):
    """Start time for a missing span anchored at hyp word `hyp_index`.

    Normally the t of the segment containing that hyp word; if the index is
    at the end of the hyp words, the nearest previous segment (last_t).
    """
    if hyp_index < len(word_times):
        return word_times[hyp_index]
    return last_t


def main(argv):
    if len(argv) != 3:
        print(f"usage: {argv[0]} hyp.jsonl ref.txt", file=sys.stderr)
        return 2

    segments = load_segments(argv[1])
    with open(argv[2], encoding="utf-8") as fh:
        ref_words = normalize_words(fh.read())

    hyp_words = []
    word_times = []  # hyp word index -> t of the segment it came from
    for start, words in segments:
        hyp_words.extend(words)
        word_times.extend([start] * len(words))
    last_t = segments[-1][0] if segments else 0.0

    matcher = difflib.SequenceMatcher(None, ref_words, hyp_words, autojunk=False)

    matched = sum(block.size for block in matcher.get_matching_blocks())
    ref_total = len(ref_words)
    percent = 100.0 * matched / ref_total if ref_total else 0.0
    print(f"coverage: {percent:.1f}% (matched {matched} / {ref_total} ref words)")

    dups = duplicated_4grams(hyp_words, ref_words)
    print(f"duplicated_4grams: {len(dups)}")
    for gram in dups[:MAX_EXAMPLES]:
        print("  " + " ".join(gram))

    out_of_order = sum(
        1 for prev, cur in zip(segments, segments[1:]) if cur[0] < prev[0]
    )
    print(f"out_of_order: {out_of_order}")

    spans = []
    for tag, i1, i2, j1, _j2 in matcher.get_opcodes():
        if tag in ("delete", "replace") and i2 > i1:
            spans.append((i2 - i1, i1, j1))
    spans.sort(key=lambda span: -span[0])  # longest first; stable for ties
    print("missing_spans:")
    for size, i1, j1 in spans[:MAX_EXAMPLES]:
        preview = " ".join(ref_words[i1:i1 + SPAN_PREVIEW_WORDS])
        t = span_timestamp(j1, word_times, last_t)
        print(f'  {size} words @ ~t={t:.1f}s: "{preview}"')

    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
