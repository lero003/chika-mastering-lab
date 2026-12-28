"""Port check: native SideClarity against the saved Stage 1 PCM and decisions.

Usage:
  .venv/bin/python tests/side_clarity_reference.py \
      --run runs/20261228-122430-stage1 \
      --harness .build/stage2/side_clarity_harness \
      --out .build/stage2/reference-report.json
"""

from __future__ import annotations

import argparse
import json
import subprocess
import tempfile
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
TRACK_COUNT = 18


def contiguous_true_ranges(mask: np.ndarray, merge_gap: int = 0) -> list[tuple[int, int]]:
    indices = np.flatnonzero(mask)
    if len(indices) == 0:
        return []
    breaks = np.flatnonzero(np.diff(indices) > merge_gap + 1)
    starts = np.r_[indices[0], indices[breaks + 1]]
    ends = np.r_[indices[breaks], indices[-1]] + 1
    return [(int(a), int(b)) for a, b in zip(starts, ends)]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--run", required=True, type=Path)
    parser.add_argument("--harness", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()
    run = args.run.resolve()
    harness = args.harness.resolve()
    capture = run / "validation" / "stage_pcm"
    reports = run / "data" / "stage_reports" / "candidate"
    rate = 48_000
    result = {"tracks": {}, "notes": []}
    total_eligible_blocks = 0
    all_decisions_match = True
    protected_errors = []
    with tempfile.TemporaryDirectory(prefix="chika-side-ref-") as temporary:
        temp = Path(temporary)
        for index in range(1, TRACK_COUNT + 1):
            old = json.loads((reports / f"side-report-{index:02d}.json").read_text())
            input_path = capture / f"side-input-{index:02d}.f32"
            reference_path = capture / f"side-output-{index:02d}.f32"
            native_raw = temp / f"native-{index:02d}.f32"
            native_json = temp / f"native-{index:02d}.json"
            subprocess.run(
                [str(harness), str(input_path), str(native_raw), str(native_json)],
                check=True, stdout=subprocess.DEVNULL,
            )
            native = json.loads(native_json.read_text())
            ref_pcm = np.fromfile(reference_path, dtype="<f4").reshape(-1, 2)
            in_pcm = np.fromfile(input_path, dtype="<f4").reshape(-1, 2)
            out_pcm = np.fromfile(native_raw, dtype="<f4").reshape(-1, 2)
            old_blocks = [b["index"] for b in old["blocks"] if b["selected"]]
            native_blocks = [b["index"] for b in native["blocks"] if b["eligible"]]
            old_masks = {
                b["index"]: (1 if "4-8" in b["targetBands"] else 0)
                | (2 if "8-12" in b["targetBands"] else 0)
                for b in old["blocks"] if b["selected"]
            }
            native_masks = {
                b["index"]: b["mask"] for b in native["blocks"] if b["eligible"]
            }
            decisions_match = old_blocks == native_blocks and old_masks == native_masks
            all_decisions_match = all_decisions_match and decisions_match
            total_eligible_blocks += len(native_blocks)
            difference = out_pcm.astype(np.float64) - ref_pcm.astype(np.float64)
            max_difference = float(np.max(np.abs(difference)))
            changed = np.flatnonzero(np.any(difference != 0, axis=1))
            changed_ranges = []
            changed_count = 0
            if max_difference > 1e-6:
                changed_mask = np.any(difference != 0, axis=1)
                changed_count = int(changed_mask.sum())
                changed_ranges = [
                    [round(float(a) / rate, 6), round(float(b) / rate, 6)]
                    for a, b in contiguous_true_ranges(changed_mask, merge_gap=rate // 4)
                ]
            track = {
                "eligibleBlocks": native_blocks,
                "oldEligibleBlocks": old_blocks,
                "decisionsMatch": decisions_match,
                "nativeApplied": native["applied"],
                "nativeReason": native["reason"],
                "nativeProtectionIntervals": native["protectionIntervals"],
                "nativeProtectedSeconds": native["protectedSeconds"],
                "maxDifferenceFromStage1": max_difference,
                "stage1DifferenceRangesSeconds": changed_ranges,
                "changedSamples": changed_count,
                "maxMidDelta": native["maxMidDelta"],
                "length": int(len(out_pcm)),
            }
            if index != 6 and max_difference > 1e-6:
                protected_errors.append(f"track {index:02d}: stage PCM differs by {max_difference}")
            if index in (3, 16, 17):
                if not np.array_equal(in_pcm, out_pcm):
                    protected_errors.append(f"track {index:02d}: protected track changed")
            if index == 8:
                start, end = 15 * rate, 40 * rate
                if not np.array_equal(in_pcm[start:end], out_pcm[start:end]):
                    protected_errors.append("track 08: A-melody 15-40 s changed")
            result["tracks"][f"{index:02d}"] = track
    if total_eligible_blocks != 31:
        protected_errors.append(f"eligible block count {total_eligible_blocks} != 31")
    result["eligibleTracks"] = sorted(
        int(index) for index, track in result["tracks"].items() if track["eligibleBlocks"]
    )
    result["totalEligibleBlocks"] = total_eligible_blocks
    result["allDecisionsMatchStage1"] = all_decisions_match
    result["reportedDifferences"] = [
        {
            "track": "06",
            "maxDifference": result["tracks"]["06"]["maxDifferenceFromStage1"],
            "rangesSeconds": result["tracks"]["06"]["stage1DifferenceRangesSeconds"],
            "reason": "channel imbalance protection (fourth 4 s block of track 06)",
        }
    ]
    result["errors"] = protected_errors
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print(f"eligible tracks: {result['eligibleTracks']}; blocks: {total_eligible_blocks}")
    print(f"decisions match Stage 1: {all_decisions_match}")
    print(f"track 06 max diff (expected protection difference): {result['tracks']['06']['maxDifferenceFromStage1']:.6g}")
    print(f"errors: {protected_errors}")
    if protected_errors or not all_decisions_match:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
