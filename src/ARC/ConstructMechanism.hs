-- Stage F0 mechanism tasks: frozen synthetic generators for the constructive
-- Scene -> Scene search.  Every instance has 3 training pairs and 1 heldout
-- pair; the heldout OUTPUT is read only by the scorer AFTER `runProgram` has
-- produced a prediction from the heldout INPUT alone.  Expectations are frozen
-- here (status under F0_ConstructOnly, program kind, heldout exactness, one
-- family-specific extra predicate); the old solver (F0_FrozenE51) and the
-- integrated configuration are reported alongside and never define success.
--
-- Seeds 1..3 are the development set used while the grammar was written;
-- `--seeds 4,5,6` generates a disjoint evaluation set from the same frozen
-- generators (the report says which set a number comes from).
module ARC.ConstructMechanism
  ( FamilyF0(..), InstanceF0(..), ExpectF0(..), instancesF0, instanceTaskF0, expectedF0, expectedUnder, extraHoldsF0, runMechanismF0, packGrid, leakFree
  ) where
import Synthesis.Collection.Front
import Synthesis.Collection.Construct.Types (Axis(..), bagOf)
import Synthesis.Collection.Construct.Search
import Synthesis.Collection.Construct.Program
import Synthesis.Collection.Construct.Evidence (constructResultJSON)
import Synthesis.Collection.Geometry.View (ViewId(..), viewRegions, ViewResult(..))
import ARC.StageDEvaluate (configByNameD)
import ARC.StageAEvaluate (trainExactOf)
import ARC.Dataset (Task(..), TestPair(..))
import ARC.Evaluate (jsonString)
import ARC.InducedR1Evaluate (objectJSON, arrayJSON, boolJSON)
import Latent.Grid
import Control.Exception (evaluate)
import Control.Monad (forM)
import GHC.Clock (getMonotonicTimeNSec)
import System.Directory (createDirectoryIfMissing)
import System.FilePath ((</>))
import System.Timeout (timeout)
import Data.Maybe (isJust, fromMaybe)
import Data.List (isInfixOf)
import qualified Data.Map.Strict as M

data FamilyF0 = GroupPackHorizontal | GroupPackVertical | AxisSwitchAcrossCases | VariableObjectMultiplicity | PermutationInvariantExtraction
  | DuplicateAppearanceMultiplicity | OutputCCFusion | AmbiguousSelectionNegative | GroupNotSufficient | ConstructNewObjectNegative
  | AmbiguousAxisNegative | BackgroundAndCanvas | ProvenanceAndNoTestLeakage | NonTrivialCrossObjectRelation | SetToListWitness
  deriving (Eq,Ord,Show,Enum,Bounded)
data InstanceF0 = InstanceF0 { ifFamily :: FamilyF0, ifSeed :: Int, ifTrain :: [(Grid,Grid)], ifHeld :: (Grid,Grid), ifNote :: String } deriving (Eq,Show)
data ExpectF0 = ExpectF0 { efStatus :: ConstructStatus, efKind :: String, efHeldout :: Bool, efExtra :: String } deriving (Eq,Show)

-- ---------------------------------------------------------------- grid helpers

grid :: Int -> Int -> Int -> [(Int,Int,Int)] -> Grid
grid w h bg cells=either (\e->error ("mechanism grid: "++e)) id (mkGrid [[maybe bg id (M.lookup (x,y) m) | x<-[0..w-1]] | y<-[0..h-1]])
  where m=M.fromList [((a,b),c) | (a,b,c)<-cells]
solid :: Int -> Int -> Int -> Int -> Int -> [(Int,Int,Int)]
solid x y w h c=[(x+a,y+b,c) | a<-[0..w-1], b<-[0..h-1]]
box :: Int -> Int -> Int -> Int -> Int -> [(Int,Int,Int)]
box x y w h c=[(x+a,y+b,c) | a<-[0..w-1], b<-[0..h-1], a==0 || b==0 || a==w-1 || b==h-1]
-- an object as (colour, cells in its own frame)
type Obj=(Int,[(Int,Int)])
boxObj :: Int -> Int -> Int -> Obj
boxObj w h c=(c,[(a,b) | (a,b,_)<-box 0 0 w h c])
at :: Int -> Int -> Obj -> [(Int,Int,Int)]
at x y (c,cells)=[(x+a,y+b,c) | (a,b)<-cells]
extent :: Obj -> (Int,Int)
extent (_,cells)=(maximum (map fst cells)+1,maximum (map snd cells)+1)

-- Pack semantics of the generator (independent of the solver's executor): AlignMin, gap, anchor, tight or fixed canvas.
packGrid :: Axis -> Int -> (Int,Int) -> Int -> Maybe (Int,Int) -> [Obj] -> Grid
packGrid ax gap (ax0,ay0) bg canvas objs=
  let go _ []=[]
      go cursor (o:rest)=let (w,h)=extent o; origin=if ax==AX then (cursor,ay0) else (ax0,cursor) in (o,origin):go (cursor+(if ax==AX then w else h)+gap) rest
      placed=concat [at x y o | (o,(x,y))<-go (if ax==AX then ax0 else ay0) objs]
      (cw,ch)=fromMaybe (maximum [x | (x,_,_)<-placed]+1,maximum [y | (_,y,_)<-placed]+1) canvas
  in grid cw ch bg placed

-- ---------------------------------------------------------------- expectations

expectedF0 :: FamilyF0 -> ExpectF0
expectedF0 f=case f of
  GroupPackHorizontal->ExpectF0 ConstructTrainExact "constructive_group_pack" True "selector_is_hollow_predicate"
  GroupPackVertical->ExpectF0 ConstructTrainExact "constructive_group_pack" True "axis_resolves_to_Y"
  AxisSwitchAcrossCases->ExpectF0 ConstructTrainExact "constructive_group_pack" True "axis_is_relation"
  VariableObjectMultiplicity->ExpectF0 ConstructTrainExact "constructive_group_pack" True "heldout_has_more_objects_than_any_training_case"
  PermutationInvariantExtraction->ExpectF0 ConstructTrainExact "constructive_group_pack" True "prediction_identical_under_permuted_extraction"
  DuplicateAppearanceMultiplicity->ExpectF0 ConstructTrainExact "constructive_group_pack" True "selected_bag_has_multiplicity_two"
  OutputCCFusion->ExpectF0 ConstructTrainExact "constructive_group_pack" True "output_components_fewer_than_placed_objects"
  AmbiguousSelectionNegative->ExpectF0 ConstructTrainExact "constructive_group_pack" True "colour_and_hollow_alternatives_both_retained"
  GroupNotSufficient->ExpectF0 ConstructTrainExact "constructive_select_place" True "pack_family_evaluated_but_place_fits"
  ConstructNewObjectNegative->ExpectF0 NoFitInBoundedGrammar "none" False "no_observed_match_and_both_families_evaluated"
  AmbiguousAxisNegative->ExpectF0 ConstructTrainExact "constructive_group_pack" True "relation_axis_rejected_as_structured_failure"
  BackgroundAndCanvas->ExpectF0 ConstructTrainExact "constructive_group_pack" True "background_kind_as_designed"
  ProvenanceAndNoTestLeakage->ExpectF0 ConstructTrainExact "constructive_group_pack" True "program_json_leak_free_and_single_input_replay"
  NonTrivialCrossObjectRelation->ExpectF0 ConstructTrainExact "constructive_group_pack" True "anchor_from_other_object"
  SetToListWitness->ExpectF0 NoFitInBoundedGrammar "none" False "order_ambiguity_reported"

-- Frozen expectations under the ablation configurations where they differ.
expectedUnder :: String -> FamilyF0 -> ExpectF0
expectedUnder cfg f
  | cfg=="F0_NoRelationAxis" && f==AxisSwitchAcrossCases = ExpectF0 NoFitInBoundedGrammar "none" False "relation_axis_required"
  | cfg=="F0_NoRelationAxis" && f==AmbiguousAxisNegative = (expectedF0 f) {efExtra="literal_axis_only"}      -- the relation axis is not offered, so no AmbiguousAxis rejection can be recorded
  | cfg=="F0_IndividualFirst" && f==GroupNotSufficient = (expectedF0 f) {efExtra="place_family_fits"}        -- Place is scheduled first, the Pack family is legitimately never pulled
  | otherwise = expectedF0 f

-- ---------------------------------------------------------------- instances

instancesF0 :: [Int] -> [InstanceF0]
instancesF0 seeds=[InstanceF0 f s (train f s) (held f s) (note f) | f<-[minBound..maxBound], s<-seeds]
  where
    train f s=[pair f s i | i<-[0..2]]
    held f s=pair f s 3
    -- per-seed colour palettes: hollow boxes get colours that vary per box and per case, distractors others
    palette s=[[3,6,1,4,7,9,2,8],[6,2,9,3,1,5,4,7],[1,8,3,5,2,6,9,4],[4,9,2,7,3,8,1,6],[7,1,6,2,9,4,8,3],[2,5,8,1,6,3,7,9]]!!((s-1) `mod` 6)
    col s k=palette s!!(k `mod` 8)
    note f=case f of
      GroupPackHorizontal->"2-3 hollow boxes (colours vary per box and per case) with pairwise disjoint x-projections plus solid distractor blocks; the output packs the hollow boxes left to right, gap 0, anchor (0,0), tight canvas, background 0"
      GroupPackVertical->"as GroupPackHorizontal with pairwise disjoint y-projections (x-projections overlap); the output packs top to bottom"
      AxisSwitchAcrossCases->"cases 0 and 2 arrange the hollow boxes horizontally, case 1 vertically (heldout: vertically); only the input-evaluated relation axis fits all cases"
      VariableObjectMultiplicity->"2/3/4 hollow boxes in the training cases, 5 in the heldout; the output count follows the input"
      PermutationInvariantExtraction->"a GroupPackHorizontal instance whose prediction is additionally recomputed under five permutations of the extractor's object enumeration"
      DuplicateAppearanceMultiplicity->"two hollow boxes with the SAME colour and size plus one different box: both copies must appear in the output (a Set of appearances would lose one)"
      OutputCCFusion->"two hollow boxes of the SAME colour packed with gap 0 fuse into one 4-connected component in the output: the output bag never matches the input selection, the program is still found by enumeration"
      AmbiguousSelectionNegative->"in training every hollow box has colour c and every solid block another colour: IsHollow and ColourIs c select the same group; the heldout adds a SOLID block of colour c; both programs are retained as alternatives, the cheapest (IsHollow) is selected without reading the heldout"
      GroupNotSufficient->"one hollow box among solid blocks; the output is that box with its interior filled by a constant colour: no group-preserving pack fits, SelectUnique+Place(KeepSource;FillInterior) does"
      ConstructNewObjectNegative->"the output is a solid square whose side equals the number of hollow boxes: no appearance of the output exists in the input, no implemented family can express it"
      AmbiguousAxisNegative->"seeds 1,2 (odd/even by seed parity): boxes on a diagonal (both projections disjoint => AmbiguousAxis) or a box nested inside a hollow box (NoDisjointAxis); the output is packed horizontally, so only the literal axis fits and the relation axis is a structured failure"
      BackgroundAndCanvas->"odd seeds: output background is the constant 8 while the inputs have background 0 (BgLiteral); even seeds: the input background varies per case (7/8/9/5) and the output keeps it (BgFromView)"
      ProvenanceAndNoTestLeakage->"a GroupPackHorizontal instance; the frozen program JSON is checked for target/output/observed/test/case_index keys and replayed from the heldout input alone"
      NonTrivialCrossObjectRelation->"canvas kept; the hollow boxes are packed starting at the position of the unique 1x1 marker (the smallest object), whose colour varies per case: anchor = AnchorFromObject(SelectUnique SmallestArea)"
      SetToListWitness->"hollow boxes stacked at the same x; the output packs them horizontally: SortByMin along X ties (AmbiguousOrder) and the vertical relation axis does not reproduce the output; no program, the order ambiguity is reported"
    -- a standard horizontal scene: boxes at increasing x with overlapping y-projections, distractors below
    hscene s i boxes=
      let xs=scanl (\x (w,_,_)->x+w+1+(i `mod` 2)) 1 boxes
          ys=[1+((i+k) `mod` 2) | k<-[0..]]
          cells=concat [at x y (boxObj w h c) | ((w,h,c),x,y)<-zip3 boxes xs ys]
          distractors=solid 2 9 2 2 (col s 5)++solid 7 10 3 1 (col s 6)++[(13,8,col s 7)]
          width=max 16 (maximum [x | (x,_,_)<-cells]+3)   -- the canvas grows with the object count; nothing is ever clipped
      in grid width 13 0 (cells++distractors)
    vscene s i boxes=
      let ys=scanl (\y (_,h,_)->y+h+1+(i `mod` 2)) 1 boxes
          xs=[1+((i+k) `mod` 2) | k<-[0..]]
          cells=concat [at x y (boxObj w h c) | ((w,h,c),x,y)<-zip3 boxes xs ys]
          distractors=solid 9 2 2 2 (col s 5)++solid 10 7 1 3 (col s 6)++[(8,12,col s 7)]
          height=max 16 (maximum [y | (_,y,_)<-cells]+3)
      in grid 13 height 0 (cells++distractors)
    boxesFor s i k=[(3+((i+j) `mod` 2),3+((i+2*j+s) `mod` 2),col s (j+(i `mod` 3))) | j<-[0..k-1]]
    packH objs=packGrid AX 0 (0,0) 0 Nothing objs
    packV objs=packGrid AY 0 (0,0) 0 Nothing objs
    objsOf boxes=[boxObj w h c | (w,h,c)<-boxes]
    pair f s i=case f of
      GroupPackHorizontal->let bs=boxesFor s i (2+(i `mod` 2)) in (hscene s i bs,packH (objsOf bs))
      GroupPackVertical->let bs=boxesFor s i (2+(i `mod` 2)) in (vscene s i bs,packV (objsOf bs))
      AxisSwitchAcrossCases->let bs=boxesFor s i (2+(i `mod` 2)) in if odd i then (vscene s i bs,packV (objsOf bs)) else (hscene s i bs,packH (objsOf bs))
      VariableObjectMultiplicity->let bs=boxesFor s i (2+i) in (hscene s i bs,packH (objsOf bs))
      PermutationInvariantExtraction->let bs=boxesFor s (i+1) (2+(i `mod` 2)) in (hscene s (i+1) bs,packH (objsOf bs))
      DuplicateAppearanceMultiplicity->
        let c=col s i; bs=[(3,3,c),(4+(i `mod` 2),3,col s (i+3)),(3,3,c)] in (hscene s i bs,packH (objsOf bs))
      OutputCCFusion->
        let c=col s (i+1); bs=[(3,3+(i `mod` 2),c),(4,3,c)]++[(3,4,c) | i>=2] in (hscene s i bs,packH (objsOf bs))
      AmbiguousSelectionNegative->
        let c=col s 0; d=col s 4; bs=[(3,3,c),(4,3+(i `mod` 2),c)]++[(3,4,c) | odd i]
            xs=scanl (\x (w,_,_)->x+w+1) 1 bs
            cells=concat [at x 1 (boxObj w h k) | ((w,h,k),x)<-zip bs xs]
            distractor=if i==3 then solid 2 9 2 2 c++solid 9 9 2 2 d else solid 2 9 2 2 d++solid 9 9 2 2 d
        in (grid 16 13 0 (cells++distractor),packH (objsOf bs))
      GroupNotSufficient->
        let w=3+(i `mod` 2); h=3+((i+1) `mod` 2)+(s `mod` 2); c=col s i; fillC=col s 4
            inp=grid 14 12 0 (at (2+i) 2 (boxObj w h c)++solid 1 8 2 2 (col s 5)++solid 9 1 3 2 (col s 6)++solid 8 8 2 3 (col s 7))
            -- the box re-anchored at (1,1) on a background-0 canvas with its interior filled: a pack keeps the interior empty (background), only Place(KeepSource; FillInterior) fits
            out=grid (w+1) (h+1) 0 (at 1 1 (boxObj w h c)++[(1+a,1+b,fillC) | a<-[1..w-2], b<-[1..h-2]])
        in (inp,out)
      ConstructNewObjectNegative->
        let k=2+(i `mod` 3); bs=boxesFor s i k in (hscene s i bs,grid k k 0 (solid 0 0 k k (col s 3)))
      AmbiguousAxisNegative->
        let bs=boxesFor s i 2
        in if odd s then
             -- diagonal arrangement: both projections disjoint
             let (w1,h1,c1)=bs!!0; (w2,h2,c2)=bs!!1; inp=grid 14 14 0 (at 1 1 (boxObj w1 h1 c1)++at (2+w1+(i `mod` 2)) (2+h1) (boxObj w2 h2 c2)++solid 11 1 2 2 (col s 5))
             in (inp,packH (objsOf bs))
           else
             -- nested: a small box strictly inside a big hollow box (both projections overlap)
             let (_,_,c1)=bs!!0; (w2,h2,c2)=bs!!1; bw=w2+4+(i `mod` 2); bh=h2+4; inp=grid 15 14 0 (at 1 1 (boxObj bw bh c1)++at 3 3 (boxObj w2 h2 c2)++solid 12 10 2 2 (col s 5))
             in (inp,packH [boxObj bw bh c1,boxObj w2 h2 c2])
      BackgroundAndCanvas->
        let bs=boxesFor s i (2+(i `mod` 2))
        in if odd s then (hscene s i bs,packGrid AX 0 (0,0) 8 Nothing (objsOf bs))
           else let bg=[7,8,9,5]!!i
                    -- no object may carry the background colour of its case (it would vanish into the background)
                    fixc c=if c==bg then (if bg==9 then 1 else bg+1) else c
                    bs'=[(w,h,fixc c) | (w,h,c)<-bs]
                    xs=scanl (\x (w,_,_)->x+w+1) 1 bs'
                    cells=concat [at x (1+((i+k) `mod` 2)) (boxObj w h c) | ((w,h,c),x,k)<-zip3 bs' xs [0..]]
                    distractors=solid 2 9 2 2 (fixc (col s 5))++solid 7 10 3 1 (fixc (col s 6))
                in (grid 16 13 bg (cells++distractors),packGrid AX 0 (0,0) bg Nothing (objsOf bs'))
      ProvenanceAndNoTestLeakage->let bs=boxesFor s (i+2) (2+((i+1) `mod` 2)) in (hscene s i bs,packH (objsOf bs))
      NonTrivialCrossObjectRelation->
        let bs=boxesFor s i 2; m=col s (4+i); (mx,my)=(1+(i `mod` 3),7+(i `mod` 2))
            xs=scanl (\x (w,_,_)->x+w+1) 1 bs
            cells=concat [at x 1 (boxObj w h c) | ((w,h,c),x)<-zip bs xs]
            inp=grid 18 13 0 (cells++[(mx,my,m)])
            out=packGrid AX 0 (mx,my) 0 (Just (18,13)) (objsOf bs)
        in (inp,out)
      SetToListWitness->
        let bs=boxesFor s i 2; (w1,h1,c1)=bs!!0; (w2,h2,c2)=bs!!1
            inp=grid 14 14 0 (at 2 1 (boxObj w1 h1 c1)++at 2 (2+h1) (boxObj w2 h2 c2)++solid 9 9 2 2 (col s 5))
        in (inp,packH (objsOf bs))

instanceTaskF0 :: InstanceF0 -> Task
instanceTaskF0 ins=Task (show (ifFamily ins)++"-"++show (ifSeed ins)) (ifTrain ins) [TestPair (fst (ifHeld ins)) (Just (snd (ifHeld ins)))]

-- Keys that must never appear in a frozen program.
leakFree :: String -> Bool
leakFree js=not (any (`isInfixOf` js) ["\"target\":","\"output\":","\"observed\":","\"test\":","\"case_index\":","\"training\":","\"heldout\":"])

componentCount :: Grid -> Int
componentCount g=either (const 0) (length . vrRegions) (viewRegions LegacyView g)

-- The family-specific extra predicate (construct record + frozen program + heldout INPUT only).
extraHoldsF0 :: FamilyF0 -> InstanceF0 -> Maybe ConstructResult -> Maybe ConstructProgram -> Bool
extraHoldsF0 f ins mr mp=case (f,mr) of
  (_,Nothing)->False
  (GroupPackHorizontal,_)->maybe False (\p->"IsHollow" `isInfixOf` programText p) mp
  (GroupPackVertical,_)->maybe False (\p->either (const False) (\ex->fmap fst (exAxis ex)==Just AY) (runConstruct p heldIn)) mp
  (AxisSwitchAcrossCases,_)->maybe False (\p->case cpConstructor p of Pack{pAxis=a}->a==UniqueDisjointProjectionAxis; _->False) mp
  (VariableObjectMultiplicity,_)->maybe False (\p->either (const False) (\ex->length (exSelected ex)>maximum (0:[either (const 0) (length . exSelected) (runConstruct p x) | (x,_)<-ifTrain ins])) (runConstruct p heldIn)) mp
  (PermutationInvariantExtraction,_)->maybe False (\p->let base=fmap exGrid (runConstruct p heldIn) in either (const False) (const True) base && all (\k->fmap exGrid (runConstructSeeded (Just k) p heldIn)==base) [1..5]) mp
  (DuplicateAppearanceMultiplicity,_)->maybe False (\p->either (const False) (\ex->any (>=2) (M.elems (bagOf (exSelected ex)))) (runConstruct p heldIn)) mp
  (OutputCCFusion,Just _)->maybe False (\p->or [either (const False) (\ex->componentCount (exGrid ex)<length (exPlaced ex)) (runConstruct p x) | (x,_)<-ifTrain ins]) mp
  (AmbiguousSelectionNegative,Just r)->let texts=[programText (caProgram c) | (_,c)<-crFits r] in any ("IsHollow" `isInfixOf`) texts && any ("ColourIs" `isInfixOf`) texts
  (GroupNotSufficient,Just r)->crFirstFitFamily r==Just "SelectUnique+Place" && any (\x->fsFamily x=="GroupPreserve+Pack" && fsGenerated x+fsPrefixRejected x>0) (crFamilies r)
  (ConstructNewObjectNegative,Just r)->crObservedMatches r==0 && all (\x->not (fsImplemented x) || fsGenerated x+fsPrefixRejected x>0) (crFamilies r) && crProgram r==Nothing && not (crTruncated r)
  (AmbiguousAxisNegative,Just r)->any (\x->any (\k->"AmbiguousAxis" `isInfixOf` k || "NoDisjointAxis" `isInfixOf` k) (M.keys (fsRejections x))) (crFamilies r) || any (\(_,_,why)->"AmbiguousAxis" `isInfixOf` why || "NoDisjointAxis" `isInfixOf` why) (crRejectSamples r)
  (BackgroundAndCanvas,_)->maybe False (\p->case cpConstructor p of Pack{pBg=b}->if odd (ifSeed ins) then b==BgLiteral 8 else b==BgFromView; _->False) mp
  (ProvenanceAndNoTestLeakage,_)->maybe False (\p->leakFree (programJSON p) && runConstructProgram p heldIn==Right (snd (ifHeld ins))) mp
  (NonTrivialCrossObjectRelation,_)->maybe False (\p->case cpConstructor p of Pack{pAnchor=AnchorFromObject _}->True; _->False) mp
  (SetToListWitness,Just r)->crProgram r==Nothing && (any (\x->any ("OrderError" `isInfixOf`) (M.keys (fsRejections x))) (crFamilies r) || any (\(_,_,why)->"AmbiguousOrder" `isInfixOf` why) (crRejectSamples r))
  where heldIn=fst (ifHeld ins)

-- ---------------------------------------------------------------- runner

runMechanismF0 :: FilePath -> [String] -> [Int] -> IO ()
runMechanismF0 out names seeds=do
  createDirectoryIfMissing True out
  rowsOut<-forM (instancesF0 seeds) $ \ins->do
    let label=show (ifFamily ins)++"-"++show (ifSeed ins); task=instanceTaskF0 ins
    writeFile (out </> (label++".data.json")) (objectJSON
      [("note",jsonString (ifNote ins)),("seed_set",jsonString (if ifSeed ins<=3 then "development" else "evaluation"))
      ,("train",arrayJSON [objectJSON [("input",show (rows x)),("output",show (rows y))] | (x,y)<-ifTrain ins])
      ,("heldout",objectJSON [("input",show (rows (fst (ifHeld ins)))),("output",show (rows (snd (ifHeld ins))))])
      ,("expected",expectJSON (expectedF0 (ifFamily ins)))])
    forM names $ \name->do
      cfg<-maybe (error ("unknown configuration "++name)) pure (configByNameD name)
      start<-getMonotonicTimeNSec
      let f=frontSearch SafeOnline cfg (training task)
      finished<-timeout 180000000 (evaluate (length (show f)))
      end<-getMonotonicTimeNSec
      let secs=fromIntegral (end-start)/1e9 :: Double
          g=graph f
          f0=constructRun g
          prog=program f
          cp=prog >>= progConstruct
          kind=case prog of Nothing->"none"; Just p->case (progConstruct p,progBound p) of (Just c,_)->programKind c; (_,Just bp)->boundProgramKind bp; _->if progRegion p/=Nothing then "region_program" else if progContentFirst p/=Nothing then "content_first" else "legacy"
          -- prediction from the heldout INPUT only; the heldout OUTPUT is read here, by the scorer, afterwards
          prediction=fmap (\p->runProgram p (fst (ifHeld ins))) prog
          heldExact=prediction==Just (Right (snd (ifHeld ins)))
          f0Status=fmap crStatus f0
          isF0=ccEnabled (construct cfg) && ccConstructOnly (construct cfg)
          ex=expectedUnder name (ifFamily ins)
          -- an ablation expectation that differs from the default carries its own extra predicate
          extra=case efExtra ex of
            "relation_axis_required"->cp==Nothing && f0Status==Just NoFitInBoundedGrammar
            "literal_axis_only"->maybe False (\p->case cpConstructor p of Pack{pAxis=a}->a/=UniqueDisjointProjectionAxis; _->False) cp
            "place_family_fits"->maybe False ((==Just "SelectUnique+Place") . crFirstFitFamily) f0
            _->extraHoldsF0 (ifFamily ins) ins f0 cp
          matches=if isF0 then f0Status==Just (efStatus ex) && (kind==efKind ex || (efKind ex=="none" && cp==Nothing)) && heldExact==efHeldout ex && extra else True
          json=if not (isJust finished) then objectJSON [("family",jsonString (show (ifFamily ins))),("seed",show (ifSeed ins)),("config",jsonString name),("status",jsonString "timeout")]
               else objectJSON [("family",jsonString (show (ifFamily ins))),("seed",show (ifSeed ins)),("seed_set",jsonString (if ifSeed ins<=3 then "development" else "evaluation")),("config",jsonString name)
                 ,("status",jsonString (if trainExactOf task f then "train_exact" else "no_fit")),("train_exact",boolJSON (trainExactOf task f)),("seconds",show secs)
                 ,("search_work",show (metric "search_work" g)),("program_kind",jsonString kind),("program",maybe "null" (jsonString . show) prog)
                 ,("construct_program",maybe "null" programJSON cp)
                 ,("heldout_prediction_exact",boolJSON heldExact),("heldout_prediction",maybe "null" (either (jsonString . ("error: "++)) (show . rows)) prediction)
                 ,("expected",expectJSON ex)
                 ,("f0_status",maybe "null" (jsonString . show) f0Status),("f0_reason",maybe "null" (jsonString . crReason) f0)
                 ,("f0_extra_predicate",jsonString (efExtra ex)),("f0_extra_holds",boolJSON extra),("f0_matches_expectation",if isF0 then boolJSON matches else "null")
                 ,("f0_metrics",objectJSON [(k,show (metric k g)) | k<-f0MetricNames])
                 ,("construct",maybe "null" (constructResultJSON (ifTrain ins)) f0)
                 ,("prediction_ready",boolJSON (fromMaybe False (fmap ((==ConstructTrainExact) . crStatus) f0)))]
      writeFile (out </> (label++"-"++name++".json")) json
      putStrLn (label++" "++name++(if isJust finished then " train="++show (trainExactOf task f)++" kind="++kind++" f0="++maybe "off" show f0Status++" held="++show heldExact++(if isF0 then " expect_ok="++show matches else "") else " timeout"))
      pure json
  writeFile (out </> "matrix.json") (arrayJSON (map arrayJSON rowsOut))
  where expectJSON ex=objectJSON [("f0_status",jsonString (show (efStatus ex))),("program_kind",jsonString (efKind ex)),("heldout_prediction_exact",boolJSON (efHeldout ex)),("extra",jsonString (efExtra ex))]
