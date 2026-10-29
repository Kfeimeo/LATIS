module Main where
import Synthesis.Collection.Output.Template
import Synthesis.Collection.Output.InputCtx
import Synthesis.Collection.Output.Binding
import Synthesis.Collection.Output.MapConstruct
import Synthesis.Collection.Output.Induce
import Synthesis.Collection.Geometry.View (ViewId(..), BackgroundHypothesis(..))
import Synthesis.Collection.Region.Program (RegionSelector(..))
import Synthesis.Collection.Front
import ARC.StageDEvaluate (configByNameD)
import ARC.BindingMechanism
import ARC.StageAEvaluate (trainExactOf)
import ARC.Dataset (Task(..), loadTask)
import Latent.Grid
import qualified Data.Map.Strict as M
import Data.Either (isLeft, isRight)
import Data.List (isInfixOf, isPrefixOf, sort)
import Data.Maybe (isJust, isNothing, fromJust)
import Control.Monad (unless, forM, forM_)
import System.Directory (createDirectoryIfMissing, doesFileExist)

assert :: String -> Bool -> IO ()
assert label ok=unless ok (error ("FAIL "++label)) >> putStrLn ("PASS "++label)
must :: Either String a -> a
must=either error id
cfgOf :: String -> Config
cfgOf n=maybe (error n) id (configByNameD n)
g :: [[Int]] -> Grid
g=must . mkGrid
inst :: FamilyB -> Int -> InstanceB
inst f s=head [i | i<-instancesB, ibFamily i==f, ibSeed i==s]
bindOf :: BindConfig -> InstanceB -> BindResult
bindOf c i=bindTask c (ibTrain i) (induceOutputSkeleton induceOn (map snd (ibTrain i)))
e5cfg :: BindConfig
e5cfg=outputBinding (cfgOf "E5_OutputFirstOnly")
isMod2 :: IntX -> Bool
isMod2 e=case e of XMod2 _->True; _->False
heldOk :: InstanceB -> BindResult -> Bool
heldOk i r=maybe False (\p->runBoundOutputProgram p (fst (ibHeld i))==Right (snd (ibHeld i))) (brProgram r)

main :: IO ()
main=do
  createDirectoryIfMissing True "results/stage_e5/unit_tests"
  -- 1. input context and typed evaluation on one grid
  let gin=g [[0,0,0,0,0,0],[0,3,3,0,0,0],[0,3,3,0,5,0],[0,0,0,0,0,0]]
      ctx=inputCtx gin
  assert "input ctx: canvas, colour frequencies, two legacy objects in reading order" (icW ctx==6 && icH ctx==4 && map fst (icColourFreq ctx)==[0,3,5] && either (const False) ((==[3,5]) . map oiColour . viObjects) (viewInfo ctx LegacyView))
  assert "eval: canvas, object count, largest/smallest attributes, colours" (evalIntX ctx XCanvasW==Right 6 && evalIntX ctx (XObjectCount LegacyView)==Right 2 && evalIntX ctx (XObj LegacyView LargestObject AttrWidth)==Right 2
    && evalIntX ctx (XObj LegacyView SmallestObject AttrX)==Right 4 && evalIntX ctx (XObj LegacyView LargestObject AttrRight)==Right 2 && evalColX ctx (KObj LegacyView SmallestObject)==Right 5 && evalColX ctx KLeastFrequent==Right 5 && evalColX ctx KMostFrequent==Right 0)
  assert "eval: non-unique / absent selectors are structured failures, never defaults" (isLeft (evalIntX ctx (XObj LegacyView OnlyObject AttrX)) && isLeft (evalIntX ctx (XObj LegacyView (ObjectOfColour 7) AttrX)) && isLeft (evalColX ctx (KBackground (BackgroundView NoBackground))))
  assert "eval: arithmetic layers (Add, Sub, Mod2)" (evalIntX ctx (XAdd XCanvasW (-2))==Right 4 && evalIntX ctx (XSub XCanvasW XCanvasH)==Right 2 && evalIntX ctx (XMod2 (XObj LegacyView SmallestObject AttrX))==Right 0)
  -- 2. frames: x never meets y; counts never become coordinates
  assert "frames: roles map to frames; x/y incompatible; count compatible with lengths only" (holeFrame HInt "object0/x"==FX && holeFrame HInt "object0/shape/rect/1"==FLenY && holeFrame HInt "canvas/width"==FLenX && holeFrame HColour "object0/colour"==FColour
    && not (compatibleFrame FX FY) && compatibleFrame FX FLenX && not (compatibleFrame FX FCount) && compatibleFrame FLenX FCount && not (compatibleFrame FColour FCount)
    && frameOfIntX (XSub (XObj LegacyView LargestObject AttrX) (XObj LegacyView SmallestObject AttrX))==Just FLenX && isNothing (frameOfIntX (XSub (XObj LegacyView LargestObject AttrX) (XObj LegacyView SmallestObject AttrY))))
  assert "frames: a parity (Mod2) is never offered for a coordinate hole; it is for a length hole" (not (any isMod2 (fst (intCandidates e5cfg [ctx,ctx] FX [0,1]))) && any isMod2 (fst (intCandidates e5cfg [ctx,ctx] FLenX [0,1])))
  -- 3. the frozen program reads ONE grid and carries no observed value
  let i1=inst ColourHoleInputBinding 1
      r1=bindOf e5cfg i1
      p1=fromJust (brProgram r1)
      js=boundProgramJSON p1
  assert "binding: colour hole bound to an input-derived colour; program renders every training pair and the heldout input" (brStatus r1==InputProgramTrainExact && heldOk i1 r1 && all (\(x,y)->runBoundOutputProgram p1 x==Right y) (ibTrain i1))
  assert "frozen program JSON names no observed value / case index / training grid" (not ("\"observed\"" `isInfixOf` js) && not ("\"case_index\"" `isInfixOf` js) && not ("\"training\"" `isInfixOf` js) && "inputs_only" `isInfixOf` js && "runBoundOutputProgram :: BoundOutputProgram -> Grid" `isInfixOf` js)
  assert "a different heldout input yields a different output (the program is a function of the input, not a memorised grid)" (runBoundOutputProgram p1 (g [[0,0,0,0,0,0,0,0],[0,9,9,0,0,0,0,0],[0,9,9,0,0,0,0,0],[0,0,0,0,0,0,0,0],[0,0,0,0,0,0,0,0],[0,0,0,0,0,0,0,0]])/=runBoundOutputProgram p1 (fst (ibHeld i1)))
  -- 4. constant first: the literal explanation beats an input feature that coincides on the training set
  let i2=inst ConstantColourFirst 1
      r2=bindOf e5cfg i2
      r2off=bindOf e5cfg {bcConstantFirst=False} i2
  assert "constant-first: colour slot stays a literal (E4) and the heldout prediction keeps colour 4" (brStatus r2==InputProgramTrainExact && heldOk i2 r2 && null [h | h<-brHoles r2, hbType h==HColour])
  assert "ablation ConstantFirstOff: literal slots are lifted and bound to input features; the heldout prediction changes" (brStatus r2off==InputProgramTrainExact && not (heldOk i2 r2off) && any (\h->hbType h==HColour && hbStatus h=="bound") (brHoles r2off))
  -- 5. precheck equivalence: identical bindings with and without the selector precheck, fewer evaluations with it
  let i3=inst SizeFromInputObjectBounds 2
      r3=bindOf e5cfg i3; r3n=bindOf e5cfg {bcInputPrecheck=False} i3
  assert "input precheck: same chosen bindings and status as without precheck; prechecked candidates skipped" (map hbChosen (brHoles r3)==map hbChosen (brHoles r3n) && brStatus r3==brStatus r3n && brPrechecked r3>0 && brPrechecked r3n==0 && brEvaluations r3<=brEvaluations r3n)
  -- 6. MinimalLift witness chain
  let i4=inst MinimalLiftOnlyNecessary 1
      r4=bindOf e5cfg i4
      cs=map lwCase (brLifts r4)
  assert "minimal lift: lifts happen at the first counterexample case, in case order, each with prefix renders" (not (null cs) && cs==sort cs && head cs==1 && all (\w->all snd (lwPrefixRenders w)) (brLifts r4))
  assert "ablation NoMinimalLift: no chain is recorded, binding unchanged" (null (brLifts (bindOf e5cfg {bcMinimalLift=False} i4)) && brStatus (bindOf e5cfg {bcMinimalLift=False} i4)==brStatus r4)
  -- 7. negatives
  let rConf=bindOf e5cfg (inst InputIndistinguishableOutputsNegative 1)
      rBg=bindOf e5cfg (inst BackgroundUnobservedNegative 1)
  assert "identical inputs with different outputs are a BindingConflict (no program)" (brStatus rConf==BindingConflict && isNothing (brProgram rConf) && not (null (brConflicts rConf)))
  assert "an output colour absent from the input is InputFeatureUnavailable (no program)" (brStatus rBg==InputFeatureUnavailable && isNothing (brProgram rBg))
  -- 8. one-layer Map: order invariance, overlap rejection, filter
  let i5=inst CrossCaseObjectPermutation 1
      r5=bindOf e5cfg i5
      mp5=case brProgram r5 of Just (BoundOutputProgram (MapBody m) _ _)->m; _->error "no map program"
  assert "map: hollow boxes in varying order and count -> Map(KeepSource; FillInterior) train-exact, heldout exact, order-invariant witness" (brStatus r5==InputProgramTrainExact && heldOk i5 r5 && brSkeletonBinding r5==Just OutputStructureUnavailable && maybe False (all mwOrderInvariant . mfWitness) (brMap r5) && any (\c->case c of FillInterior _->True; _->False) (mpComponents mp5))
  let twoSq=g [[0,0,0,0,0,0,0,0],[0,0,0,0,0,0,0,0],[0,2,2,0,2,2,0,0],[0,2,2,0,2,2,0,0],[0,0,0,0,0,0,0,0]]
      overlapMap=MapProgram (AllObjects LegacyView) [KeepSource SourceColour,ShellAround 1 (ConstColour 3)] CanvasAsInput BgAsInput
  assert "map: overlapping shells are RenderInvalid (never painted first-wins)" (either ("overlaps" `isInfixOf`) (const False) (runMapProgram overlapMap twoSq))
  let r6=bindOf e5cfg (inst FilterMapInputOnly 1)
  assert "map: Filter(colour==2) keeps only the colour-2 objects" (brStatus r6==InputProgramTrainExact && maybe False (\m->maybe False (\mp->case mpSource mp of ColourIs _ 2->True; _->False) (mfProgram m)) (brMap r6))
  assert "map precheck: components whose pixels contradict a training output are dropped before rendering" (maybe False ((>0) . mfPrechecked) (brMap r6))
  -- 9. alternative skeleton (tied role assignment) is tried after the best one
  let r7=bindOf e5cfg (inst AlternativeOutputASTNeeded 1)
  assert "alternative assignment: the first skeleton is unbindable, a tied alternative binds (skeleton index > 0)" (brStatus r7==InputProgramTrainExact && maybe False (>0) (brSkeletonIndex r7))
  -- 10. the full mechanism matrix under E5_OutputFirstOnly matches the frozen expectations
  rowsB<-forM instancesB $ \i->do
    let f=frontSearch SafeOnline (cfgOf "E5_OutputFirstOnly") (ibTrain i)
        e5=outputBindingRun (graph f)
        ex=expectedB (ibFamily i)
        kind=maybe "none" (\p->maybe "none" boundProgramKind (progBound p)) (program f)
        held=maybe False (\p->runProgram p (fst (ibHeld i))==Right (snd (ibHeld i))) (program f)
        ok=fmap brStatus e5==Just (exStatus ex) && held==exHeldout ex && (kind==exKind ex || (exKind ex=="none" && kind=="none"))
    unless ok (putStrLn ("  mismatch "++show (ibFamily i)++"-"++show (ibSeed i)++": status "++show (fmap brStatus e5)++" kind "++kind++" held "++show held++" expected "++show ex))
    pure (show (ibFamily i)++"-"++show (ibSeed i),ok)
  assert ("mechanism matrix: all "++show (length rowsB)++" instances match their expected E5 status / program kind / heldout prediction under E5_OutputFirstOnly") (all snd rowsB)
  -- 11. Frozen baseline unchanged: E5_FrozenE4 never opens the binding path
  let fz=frontSearch SafeOnline (cfgOf "E5_FrozenE4") (ibTrain i1)
  assert "E5_FrozenE4 never runs the binding path (outputBindingRun = Nothing) and E5_FrozenE4 == E4_Off" (isNothing (outputBindingRun (graph fz)) && cfgOf "E5_FrozenE4"==cfgOf "E4_Off" && cfgOf "E5_EfficientOldBaseline"==cfgOf "E4_Off")
  -- 12. E5_Full prefers an old train-exact program when both exist, otherwise uses the bound program
  let full=frontSearch SafeOnline (cfgOf "E5_Full") (ibTrain i1)
  assert "E5_Full solves the colour-binding instance (bound program or old program) with the heldout prediction exact" (maybe False (\p->runProgram p (fst (ibHeld i1))==Right (snd (ibHeld i1))) (program full))
  -- 13. ARC regression on the targeted real tasks (train-only files): statuses must be as reported
  let arcDir="results/stage_e4/e4-20261029-final/train_only/"
  present<-doesFileExist (arcDir++"bb43febb.json")
  arcRows<-if not present then pure [] else forM ["bb43febb","b94a9452","2dc579da","543a7ed5"] $ \tid->do
    t<-either error id <$> loadTask (arcDir++tid++".json")
    let f=frontSearch SafeOnline (cfgOf "E5_OutputFirstOnly") (training t)
        e5=outputBindingRun (graph f)
    pure (tid,maybe "none" (\r->show (brStatus r)++"/"++maybe "none" boundProgramKind (brProgram r)) e5,trainExactOf t f)
  unless (null arcRows) $ do
    assert "ARC: bb43febb / b94a9452 / 2dc579da are train-exact bound skeletons and 543a7ed5 a train-exact input-object map under E5_OutputFirstOnly" (all (\(tid,st,te)->te && st==(if tid=="543a7ed5" then "InputProgramTrainExact/input_object_map" else "InputProgramTrainExact/bound_output_skeleton")) arcRows)
    forM_ arcRows print
  writeFile "results/stage_e5/unit_tests/summary.json" ("{\"suite\":\"binding_e5\",\"passed\":true,\"mechanism_instances\":"++show (length rowsB)++",\"arc_targeted\":"++show (show arcRows)++"}\n")
  putStrLn "ALL PASS"
  where _=(isRight (Right () :: Either String ()),isJust (Nothing :: Maybe Int),"" `isPrefixOf` "",SelRoot)
