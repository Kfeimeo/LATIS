#!/usr/bin/env bash
# Portable Python experiment driver is supported; native GHC build/test runner
# is validated on Windows only. Supply an already compiled Linux binary here.
set -euo pipefail
OUT=${1:-results/stage_e51/e51-linux}
BIN=${2:?Usage: run_stage_e51.sh OUTPUT FROZEN_SOLVER}
python -I scripts/run_stage_e51.py prepare --out "$OUT" --binary "$BIN" --ghc ghc
python -I scripts/run_stage_e51.py run --out "$OUT" --mode quick40
python -I scripts/run_stage_e51.py run --out "$OUT" --mode regression26 --timeout-ms 300000
python -I scripts/run_stage_e51.py run --out "$OUT" --mode full400 --full400 --configs E51_FrozenE5,E51_Full,E51_NoStructuralPrior
python -I scripts/verify_stage_e51.py --out "$OUT"
python -I scripts/report_stage_e51.py --out "$OUT"
