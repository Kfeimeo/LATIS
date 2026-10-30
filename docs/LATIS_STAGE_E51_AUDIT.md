# Stage E5.1 pre-change audit (2026-10-30)

This audit was written before modifying Haskell sources. The historical E5 executable and current sources are preserved under `results/stage_e51/e51-20261030-main/frozen_e5/`, including SHA256, machine, compiler, Git status and source archive. Historical timing is not a paired performance control. All new paired measurements must use configurations in one new executable.

## Actual call graph and semantics

* `src/Synthesis/Collection/Output/Induce.hs`: `unifyInt` (line 81) makes literals for constant columns, otherwise reuses ANY integer column with constant difference, irrespective of role, axis or frame. Zero difference becomes `IHole`; nonzero becomes `IOff`. `unifyColour` shares equal colour columns. `unifyRole` chooses common Shape signatures; `attempt` enumerates bounded structural bijections and preserves tied assignments. `finishSkeleton` records only the FIRST creation role in `hiRole`, not all occurrences, and verifies all training grids. Different-count equal classes currently use raster ordering internally; E51 must not introduce further index matching or claim this historical limitation is solved.
* `Output/Template.hs`: `SceneT` = canvas, background, collections; `ShapeT` = Rect, Union, Difference; `ObjectT` = local Shape, colour and absolute anchor. `IntExpr` = Lit/Hole/Offset. `renderScene` rejects overlap, inversion, outside canvas, and uncovered cells under `BgNone`. Pixel evidence is `rdProvenance`. Hole observations and case IDs reside in `HoleInfo` / `Skeleton.skBindings`, not executable programs.
* `Output/Binding.hs`: `holeFrame` derives one frame from `hiRole`; Rect slots are treated as axis lengths, including lower bounds. `compatibleFrame` permits coordinate/length interchange on the same axis, and counts as lengths. This is permissive legacy compatibility, not proof of frame conversion. `intCandidates` orders constants, atoms, Add/Mod2, Sub by syntax cost. `fitHole` stops after 4 fitting expressions with the default `bcAlternativeBindings=2` (off-by-one relative to the comment). No expression-signature equivalence deletion occurs. Selector checks are repeated; contexts lazily share views/trees, but candidate evaluation is not globally cached by expression AST. `bindOne` selects each hole independently. `bindSkeleton` accepts the first fitting skeleton. `liftChain` is called AFTER binding and only produces a witness: disabling it does not change search.
* `Output/MapConstruct.hs`: `sourceObjects` applies Filter BEFORE `consistent` checks each component. Thus the suspected unfiltered-object applicability bug is absent. Components paint mandatory immutable pixels; later components cannot erase or overwrite them. `candidates` prechecks source/component pairs, forms allowed component lists, canvas/background products, then globally `sortOn mapCost`. It computes `length cands` even on early success. The reported 299,109 / 411,599 counts are complete programs AFTER component prechecking summed over tasks, not executions. `mfRendered` counts training-case renderer invocations, including failures; `scan i` charges one unit per complete program classified (possibly multiple cases). The 3000 budget therefore differs from both counts. Correct candidate #2628 is a zero-based position in the sorted prechecked program list of size 18136, not the 2628th renderer invocation. FirstFit collects up to 3 fitting Map programs, not just one.
* `Front.hs`: `outputBindingGate` precedes old search. `bcOutputFirstOnly` skips old paths. Integrated mode retains an old train-exact result if found, otherwise adopts the E5 fit. Induction is reused by the output sidecar. `operator_applications` charges binding evaluations times cases, selector rejections and Map case renders; structural induction work is separately recorded and Map construction/precheck work was undercounted. Task timeout is in `ARC.ArcTrainOnly`; Python `run_stage_e4.one` adds a 10-second hard watchdog to the configured timeout. Quick40 60 s is a task limit, not a separate E5 limit.

## Background and coordinate frames

`BgNone` means there are no residual pixels: every canvas pixel must be covered. It is NOT an observed arbitrary background colour. A uniform residual yields a literal/observed background in the output scene; the `NoBackground` input view has no colour to read. `InputCtx` distinguishes view failure from an absent background. Shape coordinates are local; placed object anchors and Region X/Y are absolute. Region widths/heights are lengths. Legacy frames conflate local lower bounds and lengths; E51 must label that ambiguity and retain a controlled legacy frontier where no explicit conversion is represented.

## Historical lineage, train-only

Complete historical JSON for both cases is copied to `frozen_e5/{bb43febb,b94a9452}.json`; the final E51 diagnostic script expands all AST occurrences instead of trusting `hiRole` alone.

| Task / Hole | creation role | observation column | FirstFit | diagnostic |
|---|---|---|---|---|
| bb43febb ?0 | object0/shape/minuend/rect/2 | [4,5] | Largest.Width-1 | Shell bounds share offsets; examine occurrence group |
| bb43febb ?1 | object0/y | [2,1] | Largest.Y | also reused in another object's Shape height: ObservedOnly, not structural identity |
| bb43febb ?2 | object2/shape/minuend/rect/2 | [2,4] | Largest.Right-2 | alternative Smallest.Width-1; same train signature, different dependency |
| bb43febb ?3 | object2/x | [6,4] | Smallest.X | absolute X |
| bb43febb ?4 | object2/y | [3,7] | Smallest.Y | absolute Y |
| b94a9452 ?0 | canvas/width | [4,3,5] | Largest.Width | canvas square sharing is an explicit restricted template interpretation, not a theorem about unseen outputs |
| b94a9452 ?1 | object0/shape/subtrahend/rect/0 | [1,1,2] | Largest.Right-Smallest.Right | requires relative/local interpretation; preserve compatible frontier |
| b94a9452 ?2 | object0/shape/subtrahend/rect/2 | [2,1,2] | Largest.Right-Smallest.X | relative length expression |
| b94a9452 ?3 | object0/colour | [4,3,6] | leastFrequentColour | alternative Smallest colour |
| b94a9452 ?4 | object1/shape/rect/2 | [1,0,0] | Smallest.Width-1 | square size |
| b94a9452 ?5 | object1/colour | [2,1,4] | Largest colour | swap colour dependency |

The single creation frame can hide incompatible later uses. Equal columns alone prove CaseAgreement. Existing offset relations also need scope evidence; same-object shell offsets can be retained as a restricted construction interpretation, while cross-object coincidences need independent roots.

## Defaults, scripts and provenance discrepancies

Actual `bindOn` defaults: 20000 evaluations/hole, 2 extra binding parameter, 6 skeleton alternatives, 3000 Map program classifications, Add range 3. The E5 archived metadata incorrectly says 3000/hole and 3 skeleton alternatives. `E5_Full` uses `bindOn {bcMapEnabled=True}`. `E5_FrozenE4 == E4_Off == E5_EfficientOldBaseline`; this is NOT E5_Full. E51_FrozenE5 must mean E5_Full.

`scripts/run_stage_e5.py` reuses `run_stage_e4.one`; completed records are skipped on resume. `prepare` strips test fields; solvers receive only `train_only/*.json` with `test=[]`. Official labels must never be opened. regression26 IDs come from historical E31 results; solutions are rerun, not supplied to search. `verify_stage_e5.py` independently implements input features and Map rendering and reuses the independent Python E4 renderer. Its perturbation-change requirement is overly strong for legitimate constant programs and must not be used as a correctness oracle. It does not independently verify typed occurrences or prune prefixes. E51 needs these additional checks. Stage B NF/VSA is untouched; its long suite is not required and must be marked not_run.
