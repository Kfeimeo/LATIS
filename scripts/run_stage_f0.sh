#!/usr/bin/env bash
# Portable Python experiment driver; the native GHC build/test runner is validated on Windows only.
# Supply an already compiled Linux binary here (ghc -O2 -XGHC2021 -rtsopts -eventlog -fno-omit-yields -isrc app/Main.hs).
set -euo pipefail
OUT=${1:-results/stage_f0/f0-linux}
BIN=${2:?Usage: run_stage_f0.sh OUTPUT FROZEN_SOLVER}
python -I scripts/run_stage_f0.py prepare --out "$OUT" --binary "$BIN" --ghc ghc
"$OUT/solver.exe" construct-mechanism --out "$OUT/mechanism_dev" --seeds 1,2,3
"$OUT/solver.exe" construct-mechanism --out "$OUT/mechanism_eval" --seeds 4,5,6
python -I scripts/run_stage_f0.py run --out "$OUT" --mode quick40 --configs F0_FrozenE51,F0_ConstructOnly,F0_Integrated,F0_NoGroupPriority,F0_IndividualFirst,F0_NoRelationAxis,F0_NoSetObservation,F0_NoSemanticDAG
python -I scripts/run_stage_f0.py run --out "$OUT" --mode regression26 --timeout-ms 300000
python -I scripts/run_stage_f0.py run --out "$OUT" --mode full400 --full400 --configs F0_FrozenE51,F0_Integrated,F0_ConstructOnly,F0_NoGroupPriority
python -I scripts/verify_stage_f0.py --out "$OUT"
python -I scripts/report_stage_f0.py --out "$OUT"
