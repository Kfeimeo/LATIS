module Main where
import Synthesis.Collection.Construct.Types
import Synthesis.Collection.Construct.Scene
import Synthesis.Collection.Construct.Predicate
import Synthesis.Collection.Construct.Program
import Synthesis.Collection.Construct.Search
import Synthesis.Collection.Construct.Evidence
import Synthesis.Collection.Output.MapConstruct (Component(..), ColourSpec(..))
import Synthesis.Collection.Geometry.View (ViewId(..), BackgroundHypothesis(..))
import Synthesis.Collection.Geometry.Cover (Rect(..))
import Synthesis.Collection.Front (Config(..), frontSearch, Mode(..), program, runProgram, progConstruct, graph, constructRun)
import ARC.StageDEvaluate (configByNameD)
import ARC.ConstructMechanism
import Latent.Grid
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Data.Either (isLeft, isRight)
import Data.List (isInfixOf, sort, nub)
import Data.Maybe (isJust, isNothing, fromJust)
import Control.Monad (unless, forM_)
import System.Directory (createDirectoryIfMissing)

assert :: String -> Bool -> IO ()
assert label ok=unless ok (error ("FAIL "++label)) >> putStrLn ("PASS "++label)
g :: [[Int]] -> Grid
g=either error id . mkGrid
cfgOf :: String -> Config
cfgOf n=maybe (error n) id (configByNameD n)
f0cfg :: ConstructConfig
f0cfg=construct (cfgOf "F0_ConstructOnly")
inst :: FamilyF0 -> Int -> InstanceF0
inst f s=head [i | i<-instancesF0 [s], ifFamily i==f]
searchOn :: ConstructConfig -> InstanceF0 -> ConstructResult
searchOn c i=searchConstruct c (ifTrain i)
heldOk :: InstanceF0 -> ConstructResult -> Bool
heldOk i r=maybe False (\p->runConstructProgram p (fst (ifHeld i))==Right (snd (ifHeld i))) (crProgram r)
sc :: Grid -> InputScene
sc=either (error . errorText) id . extractScene LegacyView
objs :: Grid -> [SceneObj]
objs=sceneObjects . sc
fitTexts :: ConstructResult -> [String]
fitTexts r=sort [programText (caProgram c) | (_,c)<-crFits r]

main :: IO ()
main=do
  createDirectoryIfMissing True "results/stage_f0/unit_tests"
  -- 1. scenes, refs, appearance bags (duplicates counted)
  let twin=g [[0,0,0,0,0,0,0,0,0],[0,3,3,3,0,3,3,3,0],[0,3,0,3,0,3,0,3,0],[0,3,3,3,0,3,3,3,0],[0,0,0,0,0,0,0,5,5],[0,0,0,0,0,0,0,5,5]]
      s1=sc twin
  assert "extraction: three legacy objects with distinct refs; two identical appearances counted twice in the bag" (M.size (isObjects s1)==3 && length (nub (map soRef (sceneObjects s1)))==3 && M.elems (bagOf (sceneObjects s1))==[2,1] || M.elems (bagOf (sceneObjects s1))==[1,2])
  assert "appearance: translation erased, shape and colour kept" (let [a,b,_]=[o | o<-sceneObjects s1, soColour o==3]++[o | o<-sceneObjects s1, soColour o==5] in appearanceOf a==appearanceOf b && apColour (appearanceOf a)==3)
  assert "seeded extraction relabels refs only" (let Right s2=extractSceneSeeded (Just 7) LegacyView twin in sort (map (appearanceOf) (sceneObjects s2))==sort (map appearanceOf (sceneObjects s1)) && M.keys (isObjects s2)==M.keys (isObjects s1))
  -- 2. predicates
  let ring=S.fromList [Coord x y | x<-[0..2], y<-[0..2], not (x==1 && y==1)]
      cshape=S.fromList [Coord x y | x<-[0..2], y<-[0..2], not (x==1 && y==1), not (x==2 && y==1)]
      lshape=S.fromList [Coord 0 0,Coord 0 1,Coord 0 2,Coord 1 2]
      thick=S.fromList [Coord x y | x<-[0..4], y<-[0..4], not (x==2 && y==2)]   -- hole but not a rectangle frame of ... it is: bbox minus 1x1 inner rect
      twoHoles=S.fromList [Coord x y | x<-[0..4], y<-[0..2], not ((x==1 || x==3) && y==1)]
      solidM=S.fromList [Coord x y | x<-[0..2], y<-[0..1]]
  assert "IsHollow: ring, thick frame and a two-hole bar are hollow; C, L, solid and a single pixel are not" (isHollowMask ring && isHollowMask thick && isHollowMask twoHoles && not (isHollowMask cshape) && not (isHollowMask lshape) && not (isHollowMask solidM) && not (isHollowMask (S.singleton (Coord 0 0))))
  assert "IsHollowRectangle: ring and thick frame yes; two-hole bar no (two inner rectangles); solid no" (isHollowRectangleMask ring && isHollowRectangleMask thick && not (isHollowRectangleMask twoHoles) && not (isHollowRectangleMask solidM))
  assert "IsSolidRectangle: solid yes, ring no" (isSolidRectangleMask solidM && not (isSolidRectangleMask ring))
  assert "holesOfMask counts enclosed components" (length (holesOfMask twoHoles)==2 && length (holesOfMask ring)==1 && null (holesOfMask cshape))
  -- 3. provable partial order and its bounded model check
  let preds=basePredicates [3,5]++[PAnd IsHollow (ColourIs 3)]
      edges=refinementEdges preds
      has a b=any (\e->reSpecific e==a && reGeneral e==b) edges
  assert "edges: IsHollowRectangle <= IsHollow, And(P,Q) <= P and <= Q, everything <= All" (has IsHollowRectangle IsHollow && has (PAnd IsHollow (ColourIs 3)) IsHollow && has (PAnd IsHollow (ColourIs 3)) (ColourIs 3) && has IsHollow PAll && not (has IsHollow IsHollowRectangle) && not (has (ColourIs 3) IsHollow))
  assert "bounded model check (3x3, every mask, two colours) refutes none of the proven edges" (all (\e->isNothing (boundedModelCheck 3 e)) edges)
  assert "the model check refutes the false implication IsHollow => IsHollowRectangle" (isJust (boundedModelCheck 4 (RefinementEdge IsHollow IsHollowRectangle "false")))
  assert "equal training signatures never become an edge (ColourIs 3 and IsHollow select the same objects of this scene but are incomparable)" (not (has (ColourIs 3) IsHollow) && not (has IsHollow (ColourIs 3)))
  -- 4. selection / axis / order failures are structured, never defaults
  let env=envFor Nothing twin
      hollowSet=FilterSet IsHollow (ExtractObjects LegacyView)
  assert "SelectUnique TheOnly on two objects fails; LargestArea tie fails; SmallestArea unique succeeds" (isLeft (evalRef env (SelectUnique TheOnly hollowSet)) && isLeft (evalRef env (SelectUnique LargestArea hollowSet)) && isRight (evalRef env (SelectUnique SmallestArea (ExtractObjects LegacyView))))
  let Right (_,hs)=evalSet env hollowSet
  assert "UniqueDisjointProjectionAxis: x-disjoint, y-overlapping -> X" (fmap fst (resolveAxis UniqueDisjointProjectionAxis hs)==Right AX)
  assert "UniqueDisjointProjectionAxis: fewer than two objects -> AmbiguousAxis" (case resolveAxis UniqueDisjointProjectionAxis (take 1 hs) of Left (AxisError m)->"AmbiguousAxis" `isInfixOf` m; _->False)
  let diag=g [[3,3,3,0,0,0],[3,0,3,0,0,0],[3,3,3,0,0,0],[0,0,0,5,5,5],[0,0,0,5,0,5],[0,0,0,5,5,5]]
      nested=g [[3,3,3,3,3,3,3],[3,0,0,0,0,0,3],[3,0,5,5,5,0,3],[3,0,5,0,5,0,3],[3,0,5,5,5,0,3],[3,0,0,0,0,0,3],[3,3,3,3,3,3,3]]
  assert "both projections disjoint -> AmbiguousAxis; both overlapping -> NoDisjointAxis" ((case resolveAxis UniqueDisjointProjectionAxis (objs diag) of Left (AxisError m)->"AmbiguousAxis" `isInfixOf` m; _->False) && (case resolveAxis UniqueDisjointProjectionAxis (objs nested) of Left (AxisError m)->"NoDisjointAxis" `isInfixOf` m; _->False))
  let stacked=g [[3,3,3,0],[3,0,3,0],[3,3,3,0],[0,0,0,0],[5,5,5,5],[5,0,0,5],[5,5,5,5]]
  assert "SortByMin with equal keys -> OrderError (no reading order fallback)" (case orderObjects AX SortByMin (objs stacked) of Left (OrderError m)->"AmbiguousOrder" `isInfixOf` m; _->False)
  assert "SortByMin is a function of the set, not of the ref order" (fmap (map soRef) (orderObjects AX SortByMin hs)==fmap (map soRef) (orderObjects AX SortByMin (reverse hs)))
  -- 5. Pack semantics
  let packP=mkConstructProgram "test" (Pack hollowSet UniqueDisjointProjectionAxis SortByMin (GapLiteral 0) (AnchorLiteral 0 0) AlignMin TightBounds (BgLiteral 0))
      Right ex=runConstruct packP twin
  assert "pack: gap 0 = bbox edges touch; tight canvas 6x3; the two rings fuse into one component in the output" (rows (exGrid ex)==[[3,3,3,3,3,3],[3,0,3,3,0,3],[3,3,3,3,3,3]] && length (exPlaced ex)==2)
  let packGap=mkConstructProgram "test" (Pack hollowSet Horizontal SortByMin (GapLiteral 1) (AnchorLiteral 1 0) AlignMin TightBounds (BgLiteral 7))
  assert "pack: gap 1 and anchor (1,0) with background 7" (fmap (rows . exGrid) (runConstruct packGap twin)==Right [[7,3,3,3,7,3,3,3],[7,3,7,3,7,3,7,3],[7,3,3,3,7,3,3,3]])
  let shifted=g [[0,0,0,0,0,0,0,0,0,0],[0,0,0,0,0,0,0,0,0,0],[0,0,3,3,3,0,3,3,3,0],[0,0,3,0,3,0,3,0,3,0],[0,0,3,3,3,0,3,3,3,0],[0,0,0,0,0,0,0,0,5,5],[0,0,0,0,0,0,0,0,5,5]]
  assert "translation invariance: shifting the whole input scene leaves the packed output unchanged" (fmap exGrid (runConstruct packP shifted)==Right (exGrid ex))
  assert "permutation invariance: five relabellings of the extractor give the same grid" (all (\k->fmap exGrid (runConstructSeeded (Just k) packP twin)==Right (exGrid ex)) [1..5])
  assert "CanvasAsInput: pixels outside the input canvas are a LayoutError (the shared renderer alone would drop them)" (case runConstruct (mkConstructProgram "t" (Pack hollowSet Horizontal SortByMin (GapLiteral 6) (AnchorLiteral 0 0) AlignMin CanvasAsInput (BgLiteral 0))) twin of Left (LayoutError m)->"OutsideCanvas" `isInfixOf` m; _->False)
  assert "BgFromView under NoBackground is a ViewError" (case runConstruct (mkConstructProgram "t" (Pack (FilterSet IsHollow (ExtractObjects (BackgroundView NoBackground))) Horizontal SortByMin (GapLiteral 0) (AnchorLiteral 0 0) AlignMin TightBounds BgFromView)) twin of Left (ViewError _)->True; _->False)
  assert "empty selection is a SelectionError, not an empty grid" (case runConstruct (mkConstructProgram "t" (Pack (FilterSet (ColourIs 9) (ExtractObjects LegacyView)) Horizontal SortByMin (GapLiteral 0) (AnchorLiteral 0 0) AlignMin TightBounds (BgLiteral 0))) twin of Left (SelectionError _)->True; _->False)
  -- 5b. the direct painter agrees with the unchanged E4 template renderer on every execution below
  let agrees p grd=case runConstruct p grd of
        Right e->renderViaTemplate (exCanvas e) (exBackground e) (exPlaced e)==Right (exGrid e)
        Left _->True
  assert "differential: paintPlaced == renderScene(template) on pack programs (gap 0/1, anchors, backgrounds, shifted and permuted inputs)" (all (\(p,grd)->agrees p grd) [(packP,twin),(packGap,twin),(packP,shifted),(packP,diag),(packGap,nested)])
  assert "differential: overlap is a RenderError in the painter exactly where the template renderer rejects it" (let ov=[Placed (ObjectRef 0) 3 ring (0,0) (Rect 0 0 2 2) "a",Placed (ObjectRef 1) 5 (S.map (\(Coord x y)->Coord (x+1) y) ring) (1,0) (Rect 0 0 2 2) "b"] in isLeft (paintPlaced (Dimensions 4 3) 0 ov) && isLeft (renderViaTemplate (Dimensions 4 3) 0 ov))
  assert "differential: direct component pixels == E5 componentObject pixels for every component on every object of two scenes" (and [fmap (map (\(_,c,px)->(c,px))) (placeComponents [comp] o)==fmap (map (\(_,c,px)->(c,px))) (placeComponentsViaE5 [comp] o) | o<-objs twin++objs nested, comp<-[KeepSource SourceColour,KeepSource (ConstColour 4),FillBBox 0 SourceColour,FillBBox 1 (ConstColour 2),ShellAround 1 SourceColour,ShellAround 2 (ConstColour 7),FillInterior (ConstColour 1)]])
  -- 6. Place semantics with E5 components
  let placeP=mkConstructProgram "t" (Place (SelectUnique SmallestArea (ExtractObjects LegacyView)) [KeepSource SourceColour,ShellAround 1 (ConstColour 4)] (AnchorLiteral 0 0) TightBounds (BgLiteral 0))
  assert "place: unique smallest object kept with a thickness-1 shell, re-anchored at (0,0)" (fmap (rows . exGrid) (runConstruct placeP twin)==Right [[4,4,4,4],[4,5,5,4],[4,5,5,4],[4,4,4,4]])
  assert "place: AnchorKeepSource keeps the object's own position on the input canvas" (fmap (\e->S.toList (S.unions (map plPixels (exPlaced e)))) (runConstruct (mkConstructProgram "t" (Place (SelectUnique SmallestArea (ExtractObjects LegacyView)) [KeepSource SourceColour] AnchorKeepSource CanvasAsInput BgFromView)) twin)==Right [Coord 7 4,Coord 7 5,Coord 8 4,Coord 8 5])
  assert "pack: AnchorKeepSource is a ScopeError" (case runConstruct (mkConstructProgram "t" (Pack hollowSet Horizontal SortByMin (GapLiteral 0) AnchorKeepSource AlignMin TightBounds (BgLiteral 0))) twin of Left (ScopeError _)->True; _->False)
  -- 7. frozen program JSON: no target / observed / case index, single-input replay
  let js=programJSON packP
  assert "program JSON is leak free and declares inputs_only" (leakFree js && "\"inputs_only\":true" `isInfixOf` js && "\"constructor\":\"Pack\"" `isInfixOf` js)
  assert "witness chain reads the target only for the exact flag" (let w=witnessChainJSON packP [(twin,exGrid ex)] in "\"exact\":true" `isInfixOf` w && "\"chain\"" `isInfixOf` w)
  -- 8. the search on frozen mechanism instances (development seeds)
  let i1=inst GroupPackHorizontal 1; r1=searchOn f0cfg i1
  assert "search: GroupPackHorizontal-1 is ConstructTrainExact with a Pack over IsHollow and predicts the heldout" (crStatus r1==ConstructTrainExact && maybe False ((=="constructive_group_pack") . programKind) (crProgram r1) && heldOk i1 r1 && maybe False (("IsHollow" `isInfixOf`) . programText) (crProgram r1))
  let i3=inst AxisSwitchAcrossCases 1; r3=searchOn f0cfg i3; r3n=searchOn (construct (cfgOf "F0_NoRelationAxis")) i3
  assert "search: AxisSwitchAcrossCases needs the relation axis (NoRelationAxis: no fit, not truncated)" (crStatus r3==ConstructTrainExact && heldOk i3 r3 && maybe False (\p->case cpConstructor p of Pack{pAxis=a}->a==UniqueDisjointProjectionAxis; _->False) (crProgram r3) && crStatus r3n==NoFitInBoundedGrammar)
  let i9=inst GroupNotSufficient 1; r9=searchOn f0cfg i9
  assert "search: GroupNotSufficient falls through to SelectUnique+Place after the Pack family was explored (its prefixes are soundly rejected: the residual is not one colour)" (crStatus r9==ConstructTrainExact && crFirstFitFamily r9==Just "SelectUnique+Place" && heldOk i9 r9 && any (\f->fsFamily f=="GroupPreserve+Pack" && fsGenerated f+fsPrefixRejected f>0) (crFamilies r9))
  let i15=inst SetToListWitness 1; r15=searchOn f0cfg i15
  assert "search: SetToListWitness has no program and reports the order ambiguity as a structured rejection kind" (crProgram r15==Nothing && any (\f->any ("OrderError/AmbiguousOrder" `isInfixOf`) (M.keys (fsRejections f))) (crFamilies r15))
  let i10=inst ConstructNewObjectNegative 1; r10=searchOn f0cfg i10
  assert "search: ConstructNewObjectNegative: no observed match, both families still explored (prefixes soundly rejected), no program, not truncated" (crProgram r10==Nothing && crObservedMatches r10==0 && all (\f->not (fsImplemented f) || fsGenerated f+fsPrefixRejected f>0) (crFamilies r10) && not (crTruncated r10))
  let i7=inst OutputCCFusion 1; r7=searchOn f0cfg i7
  assert "search: OutputCCFusion found by enumeration although the output bag never matches" (crStatus r7==ConstructTrainExact && heldOk i7 r7 && crObservedMatches r7==0)
  let i14=inst NonTrivialCrossObjectRelation 1; r14=searchOn f0cfg i14
  assert "search: NonTrivialCrossObjectRelation anchors the pack at another object" (crStatus r14==ConstructTrainExact && heldOk i14 r14 && maybe False (\p->case cpConstructor p of Pack{pAnchor=AnchorFromObject _}->True; _->False) (crProgram r14))
  -- 9. observation / DAG switches change order or work, never the set of train-exact programs (small-universe differential)
  let wide=f0cfg {ccAlternatives=100000,ccAlternativeWindow=100000,ccProgramBudget=100000}
  forM_ [inst GroupPackHorizontal 2,inst OutputCCFusion 2,inst AmbiguousSelectionNegative 1,inst GroupNotSufficient 2] $ \i->do
    let on=searchOn wide i; noObs=searchOn wide {ccSetObservation=False} i; noDag=searchOn wide {ccSemanticDAG=False} i; fair=searchOn wide {ccSchedule=FairInterleave} i; indiv=searchOn wide {ccSchedule=IndividualFirst} i
    assert ("differential "++show (ifFamily i)++"-"++show (ifSeed i)++": SetObservation/SemanticDAG/schedule leave the set of train-exact programs identical") (fitTexts on==fitTexts noObs && fitTexts on==fitTexts noDag && fitTexts on==fitTexts fair && fitTexts on==fitTexts indiv && not (null (fitTexts on)))
    assert ("differential "++show (ifFamily i)++": the DAG only skips selections proven empty (fewer selection evaluations, same candidates)") (crSelectionEvals on<=crSelectionEvals noDag && crGenerated on==crGenerated noDag)
  let i8=inst AmbiguousSelectionNegative 1; r8=searchOn f0cfg i8
  assert "ambiguity retained: IsHollow and ColourIs alternatives both train-exact; the cheapest is selected; the heldout was not consulted" (crStatus r8==ConstructTrainExact && any ("ColourIs" `isInfixOf`) (fitTexts r8) && any ("IsHollow" `isInfixOf`) (fitTexts r8) && maybe False (("IsHollow" `isInfixOf`) . programText) (crProgram r8))
  -- 10. front integration: F0_ConstructOnly produces progConstruct; F0_FrozenE51 never touches the construct path
  let fr=frontSearch SafeOnline (cfgOf "F0_ConstructOnly") (ifTrain i1)
      frozen=frontSearch SafeOnline (cfgOf "F0_FrozenE51") (ifTrain i1)
  assert "front: F0_ConstructOnly solves through progConstruct and runProgram predicts the heldout" (maybe False (isJust . progConstruct) (program fr) && maybe False (\p->runProgram p (fst (ifHeld i1))==Right (snd (ifHeld i1))) (program fr))
  assert "front: F0_FrozenE51 has no construct record (path never opened)" (isNothing (constructRun (graph frozen)) && maybe True (isNothing . progConstruct) (program frozen))
  writeFile "results/stage_f0/unit_tests/summary.json" (constructResultJSON (ifTrain i1) r1)
  putStrLn "ALL PASS"
