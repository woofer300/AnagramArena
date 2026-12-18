#!/usr/bin/env python3
"""Rebuild the bundled indexes, or compare them with the vocabulary using --check."""

import argparse
from collections import defaultdict
from itertools import combinations
from pathlib import Path

RESOURCES = Path(__file__).resolve().parents[1] / "Resources"
POINTS = {3: 100, 4: 400, 5: 1200, 6: 2000, 7: 3000, 8: 4200}


def bucket_scores():
    buckets = defaultdict(set)
    with (RESOURCES / "anagram_arena_words.txt").open(encoding="ascii") as words:
        for line in words:
            word = line.strip()
            if len(word) in POINTS:
                buckets["".join(sorted(word))].add(word)
    return {key: len(words) * POINTS[len(key)] for key, words in buckets.items()}


def board_score(key, scores):
    # Combinations are already sorted, but choosing either copy of a repeated
    # letter must contribute the same dictionary bucket only once.
    return sum(
        scores.get("".join(subset), 0)
        for length in range(3, len(key) + 1)
        for subset in set(combinations(key, length))
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="verify without writing")
    args = parser.parse_args()
    scores = bucket_scores()
    for size in (6, 7, 8):
        rows = sorted((board_score(k, scores), k) for k in scores if len(k) == size)
        path = RESOURCES / f"boards_{size}.csv"
        data = "".join(f"{score},{key}\n" for score, key in rows).encode("ascii")
        if args.check:
            if not path.exists() or path.read_bytes() != data:
                raise SystemExit(f"{path.name} needs regeneration")
        else:
            path.write_bytes(data)
        print(f"{path.name}: {len(rows):,} boards, maximum {rows[-1][0]:,}")


if __name__ == "__main__":
    main()
