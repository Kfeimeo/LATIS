-- Stage E5 mechanism tasks: frozen generators whose INPUTS carry the
-- information, expectations, matrix runner.
--
-- Every instance has 3 training pairs (2 for MinimalLiftOnlyNecessary's
-- witness ordering it still has 3) and 1 heldout pair. The heldout OUTPUT is
-- read only by the scorer, after `runProgram` has produced a prediction from
-- the heldout INPUT alone (heldout_prediction_exact). Expectations are about
-- the E5 status, the program kind and the heldout prediction; the old solver
-- (E5_FrozenE4) is reported alongside and is never used to define success.
module ARC.BindingMechanism
  ( FamilyB(..), InstanceB(..), ExpectB(..), instancesB, instanceTaskB, expectedB, runMechanismB
  ) where
import Synthesis.Collection.Front
import Synthesis.Collection.Output.Induce (InduceResult(..), statusText)
import Synthesis.Collection.Output.Template (HoleType(..))
import Synthesis.Collection.Output.Binding
import Synthesis.Collection.Output.MapConstruct (MapFit(..))
import ARC.ContentFirstEvaluate (namedConfigsE5)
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
import qualified Data.Map.Strict as M

data FamilyB = ConstantColourFirst | ColourHoleInputBinding | SizeFromInputCanvas | SizeFromInputObjectBounds | ShellInputBoundGeometry
  | SharedHoleCoupling | MinimalLiftOnlyNecessary | AlternativeOutputASTNeeded | BackgroundUnobservedNegative | InputIndistinguishableOutputsNegative
  | SetMapVariableCountNonlinear | FilterMapInputOnly | CrossCaseObjectPermutation | MapOverlapInvalid | OutputOnlyNotInputExecutable
  deriving (Eq,Ord,Show,Enum,Bounded)
data InstanceB = InstanceB { ibFamily :: FamilyB, ibSeed :: Int, ibTrain :: [(Grid,Grid)], ibHeld :: (Grid,Grid), ibNote :: String } deriving (Eq,Show)
-- expected under E5_OutputFirstOnly: E5 status, program kind (None / bound_output_skeleton / input_object_map), heldout prediction exact, extra predicate name
data ExpectB = ExpectB { exStatus :: BindStatus, exKind :: String, exHeldout :: Bool, exExtra :: String } deriving (Eq,Show)

grid :: Int -> Int -> Int -> [(Int,Int,Int)] -> Grid
grid w h bg cells=either (\e->error ("mechanism grid: "++e)) id (mkGrid [[maybe bg id (M.lookup (x,y) m) | x<-[0..w-1]] | y<-[0..h-1]])
  where m=M.fromList [((a,b),c) | (a,b,c)<-cells]
rect :: Int -> Int -> Int -> Int -> Int -> [(Int,Int,Int)]
rect x y w h c=[(x+a,y+b,c) | a<-[0..w-1], b<-[0..h-1]]
shell :: Int -> Int -> Int -> Int -> Int -> [(Int,Int,Int)]
shell x y w h c=[(x+a,y+b,c) | a<-[0..w-1], b<-[0..h-1], a==0 || b==0 || a==w-1 || b==h-1]
noise :: Int -> Grid
noise k=grid 5 5 0 [((k*7+j*3) `mod` 5,(k*5+j) `mod` 5,1+((k+j) `mod` 4)) | j<-[0..3]]

expectedB :: FamilyB -> ExpectB
expectedB f=case f of
  ConstantColourFirst->ExpectB InputProgramTrainExact "bound_output_skeleton" True "colour_slot_is_literal"
  ColourHoleInputBinding->ExpectB InputProgramTrainExact "bound_output_skeleton" True "colour_hole_bound_to_input_object"
  SizeFromInputCanvas->ExpectB InputProgramTrainExact "bound_output_skeleton" True "canvas_holes_bound_to_canvas"
  SizeFromInputObjectBounds->ExpectB InputProgramTrainExact "bound_output_skeleton" True "size_holes_bound_to_object_bounds"
  ShellInputBoundGeometry->ExpectB InputProgramTrainExact "bound_output_skeleton" True "geometry_holes_bound_to_object"
  SharedHoleCoupling->ExpectB InputProgramTrainExact "bound_output_skeleton" True "single_int_hole"
  MinimalLiftOnlyNecessary->ExpectB InputProgramTrainExact "bound_output_skeleton" True "lift_chain_in_case_order"
  AlternativeOutputASTNeeded->ExpectB InputProgramTrainExact "bound_output_skeleton" True "alternative_skeleton_used"
  BackgroundUnobservedNegative->ExpectB InputFeatureUnavailable "none" False "background_hole_unbound"
  InputIndistinguishableOutputsNegative->ExpectB BindingConflict "none" False "conflict_reported"
  SetMapVariableCountNonlinear->ExpectB InputProgramTrainExact "input_object_map" True "map_after_skeleton_unavailable"
  FilterMapInputOnly->ExpectB InputProgramTrainExact "input_object_map" True "map_uses_filter"
  CrossCaseObjectPermutation->ExpectB InputProgramTrainExact "input_object_map" True "map_order_invariant"
  MapOverlapInvalid->ExpectB InputFeatureUnavailable "none" False "overlap_render_invalid_counted"
  OutputOnlyNotInputExecutable->ExpectB InputFeatureUnavailable "none" False "structure_verified_but_unbound"

instancesB :: [InstanceB]
instancesB=[InstanceB f s (train f s) (held f s) (note f) | f<-[minBound..maxBound], s<-[1..3]]
  where
    train f s=[pair f s i | i<-[0..2]]
    held f s=pair f s 3
    cols=[[3,5,7,2],[6,2,4,9],[1,8,3,5]]
    c1 s=cols!!(s-1)!!0
    c2 s=cols!!(s-1)!!1
    note f=case f of
      ConstantColourFirst->"the output square is colour 4 in every training output while the input's only object is also colour 4 on every TRAINING input; the heldout input object is colour 7: the most specific explanation (literal) predicts 4, an input-feature-first binding would predict 7"
      ColourHoleInputBinding->"the output square's colour equals the colour of the input's only object (varies per case); its position and size are literals"
      SizeFromInputCanvas->"the output canvas has the input's (varying) size and contains one fixed square: canvas holes bind to CanvasW/CanvasH"
      SizeFromInputObjectBounds->"the output is one filled rectangle at a fixed position whose width/height equal the bounding box of the LARGEST input object (a smaller distractor object is present)"
      ShellInputBoundGeometry->"the input has one solid rectangle; the output is its thickness-1 shell at the same place: Difference(Rect,Rect) holes bind to OnlyObject x/y/width/height (with +-k)"
      SharedHoleCoupling->"a bar at x and a square at x+3 on a fixed canvas where x is the input marker's x: one int hole bound once, the offset relation reused"
      MinimalLiftOnlyNecessary->"the square's x varies from case 1 on and its width only from case 2 on: the lift chain must lift x at case 1 and width at case 2 (never earlier), each with a prefix witness"
      AlternativeOutputASTNeeded->"two twin squares whose raster order swaps in case 1 (one square moves down); two coloured markers give their corners: the identity role assignment (E4 best) yields hole columns no input feature explains, the tied swapped assignment (E4 alternative) binds to the two markers"
      BackgroundUnobservedNegative->"the inputs differ (marker position) but the output background colour varies and never appears in the input: InputFeatureUnavailable for that hole, no program, no prediction"
      InputIndistinguishableOutputsNegative->"two training inputs are identical but their outputs differ: BindingConflict (no input-only function exists)"
      SetMapVariableCountNonlinear->"2..4 input squares at non-arithmetic positions; the output keeps each and adds a thickness-1 shell of colour c: E4 has no repeat structure, E5-B Map(KeepSource; ShellAround 1) fits"
      FilterMapInputOnly->"input objects of two colours; the output keeps only the colour-2 objects on the same canvas: Map(KeepSource, Filter(colour==2))"
      CrossCaseObjectPermutation->"hollow boxes whose count and raster order change per case; the output fills every interior with colour 4 and keeps the box: the map is order-invariant"
      MapOverlapInvalid->"two equal input squares one pixel apart (no unique object selector): the E4 skeleton's position holes are InputFeatureUnavailable and Map(KeepSource; ShellAround 1) is RenderInvalid(overlap); no bounded map renders the outputs"
      OutputOnlyNotInputExecutable->"shell outputs (E4 structure verified) with noise inputs: no input feature explains the holes; InputFeatureUnavailable, prediction_ready=false"
    pair f s i=case f of
      ConstantColourFirst->
        let c=if i==3 then 7 else 4; x=1+i
        in (grid 8 8 0 (rect x 1 2 1 c),grid 8 8 0 (rect 2 4 3 3 4))
      ColourHoleInputBinding->
        let c=cols!!(s-1)!!i
        in (grid 8 6 0 (rect (1+i) 1 2 2 c),grid 8 8 0 (rect 2 2 3 3 c))
      SizeFromInputCanvas->
        let w=6+i+(s `mod` 2); h=5+(i `mod` 2)+s
        in (grid w h 0 [(w-1,h-1,c2 s)],grid w h 0 (rect 1 1 2 2 (c1 s)))
      SizeFromInputObjectBounds->
        let w=2+i; h=3+(i `mod` 2)+(s `mod` 2)
        in (grid 10 10 0 (rect 1 1 w h (c1 s)++rect 8 8 1 1 (c2 s)),grid 10 10 0 (rect 2 2 w h (c2 s)))
      ShellInputBoundGeometry->
        let w=3+i; h=3+(i `mod` 2)+(s `mod` 2); x=1+i; y=1+(s `mod` 2)
        in (grid 12 12 0 (rect x y w h (c1 s)),grid 12 12 0 (shell x y w h (c1 s)))
      SharedHoleCoupling->
        let x=2+i
        in (grid 14 7 0 [(x,0,c2 s)],grid 14 7 0 (rect x 1 1 4 1++rect (x+3) 2 2 2 4))
      MinimalLiftOnlyNecessary->
        let x=1+(if i>=1 then i else 0); w=2+(if i>=2 then i-1 else 0)
        in (grid 12 8 0 (rect x 0 w 1 (c1 s)),grid 12 8 0 (rect x 3 w 2 (c2 s)))
      AlternativeOutputASTNeeded->
        -- markers (colour 3 / colour 5) mark the two squares' top-left corners; in case 1 the colour-3 square sits lower
        -- so that the raster order of the (identical) squares swaps: the identity role assignment yields x columns
        -- [1,7,3]/[8,2,6] that no input feature explains, the swapped assignment binds to the two markers
        let xl=1+i; xr=9-i; yl=if i==1 then 6 else 2; yr=2
        in (grid 12 10 0 ([(xl,yl,3),(xr,yr,5)]),grid 12 10 0 (rect xl yl 2 2 (c1 s)++rect xr yr 2 2 (c1 s)))
      BackgroundUnobservedNegative->
        let bg=[7,8,9,5]!!i; x=1+i
        in (grid 7 7 0 (rect x 1 2 2 (c1 s)),grid 7 7 bg (rect x 1 2 2 (c1 s)))
      InputIndistinguishableOutputsNegative->
        let x=if i==3 then 5 else [1,1,4]!!i; ox=[1,4,6,2]!!i
        in (grid 8 6 0 (rect x 1 1 1 (c1 s)),grid 8 6 0 (rect ox 3 2 2 (c2 s)))
      SetMapVariableCountNonlinear->
        let k=2+(i `mod` 3); xs=[(1,1),(6,2),(11,7),(3,9)]; sq=[rect x y 2 2 (c1 s) | (x,y)<-take k xs]
        in (grid 16 14 0 (concat sq),grid 16 14 0 (concat sq++concat [shell (x-1) (y-1) 4 4 (c2 s) | (x,y)<-take k xs]))
      FilterMapInputOnly->
        let keep=[rect 1 1 2 2 2,rect 6 (1+i) 1 3 2,rect 3 7 2 1 2]; drop'=[rect 4 (3+i) 2 2 1,rect 8 8 1 1 1]
            objs=take (1+i `mod` 3) keep++take (1+(i+1) `mod` 2) drop'
            k=take (1+i `mod` 3) keep
        in (grid 12 12 0 (concat objs),grid 12 12 0 (concat k))
      CrossCaseObjectPermutation->
        let boxes=[(1,1,4,4),(7,1,3,4),(1,7,5,3),(8,7,4,3)]
            order=[[0,1],[1,0,2],[2,0,1,3],[3,1]]!!i
            bs=[boxes!!j | j<-order]
        in (grid 13 11 0 (concat [shell x y w h (c1 s) | (x,y,w,h)<-bs]),grid 13 11 0 (concat [shell x y w h (c1 s)++rect (x+1) (y+1) (w-2) (h-2) 4 | (x,y,w,h)<-bs]))
      MapOverlapInvalid->
        let x=1+i
        in (grid 12 8 0 (rect x 2 2 2 (c1 s)++rect (x+3) 2 2 2 (c1 s)),grid 12 8 0 (rect x 2 2 2 (c1 s)++rect (x+3) 2 2 2 (c1 s)++shell (x-1) 1 4 4 (c2 s)++shell (x+2) 1 4 4 (c2 s)))
      OutputOnlyNotInputExecutable->
        let w=3+i; h=3+(s `mod` 2)
        in (noise (s*10+i),grid 10 10 0 (shell 1 1 w h (c1 s)))

instanceTaskB :: InstanceB -> Task
instanceTaskB ins=Task (show (ibFamily ins)++"-"++show (ibSeed ins)) (ibTrain ins) [TestPair (fst (ibHeld ins)) (Just (snd (ibHeld ins)))]

-- The family-specific extra predicate, evaluated on the E5 record only.
extraHolds :: FamilyB -> Maybe BindResult -> Bool
extraHolds f mr=case (f,mr) of
  (_,Nothing)->False
  (ConstantColourFirst,Just r)->all (\h->hbType h/=HColour) (brHoles r)
  (ColourHoleInputBinding,Just r)->any (\h->hbType h==HColour && maybe False (\t->take 7 t/="colour ") (hbChosen h)) (brHoles r)
  (SizeFromInputCanvas,Just r)->any (\h->take 6 (hbRole h)=="canvas" && hbChosen h `elem` [Just "CanvasW",Just "CanvasH"]) (brHoles r)
  (SizeFromInputObjectBounds,Just r)->any (\h->maybe False ("LargestObject" `isIn`) (hbChosen h)) (brHoles r)
  (ShellInputBoundGeometry,Just r)->length [h | h<-brHoles r, maybe False ("OnlyObject" `isIn`) (hbChosen h)]>=2
  (SharedHoleCoupling,Just r)->length [h | h<-brHoles r, hbType h==HInt]==1
  (MinimalLiftOnlyNecessary,Just r)->let cs=map lwCase (brLifts r) in cs==[1,2] || cs==[1,2,2] || (not (null cs) && cs==sortAsc cs && head cs==1)
  (AlternativeOutputASTNeeded,Just r)->maybe False (>0) (brSkeletonIndex r)
  (BackgroundUnobservedNegative,Just r)->any (\h->hbRole h=="canvas/background" && hbStatus h/="bound") (brHoles r)
  (InputIndistinguishableOutputsNegative,Just r)->not (null (brConflicts r))
  (SetMapVariableCountNonlinear,Just r)->brSkeletonBinding r==Just OutputStructureUnavailable && maybe False (isJust . mfProgram) (brMap r)
  (FilterMapInputOnly,Just r)->maybe False (\m->maybe False (\mp->take 6 (drop 0 (show mp))=="MapPro" && "ColourIs" `isIn` show mp) (mfProgram m)) (brMap r)
  (CrossCaseObjectPermutation,Just r)->maybe False (\m->isJust (mfProgram m) && all mwOrderInvariantOf (mfWitness m)) (brMap r)
  (MapOverlapInvalid,Just r)->maybe False (\m->mfProgram m==Nothing && any (\(k,n)->k=="RenderInvalid(overlap)" && n>0) (mfFailures m)) (brMap r)
  (OutputOnlyNotInputExecutable,Just r)->brSkeletonStatus r=="StructureVerifiedAllOutputs" && brProgram r==Nothing
  where sortAsc xs=foldr insert [] xs
        insert x []=[x]
        insert x (y:ys) | x<=y=x:y:ys | otherwise=y:insert x ys
        isIn needle hay=any (\i->take (length needle) (drop i hay)==needle) [0..length hay-length needle]
        mwOrderInvariantOf w=let s=show w in "mwOrderInvariant = True" `isIn` s

runMechanismB :: FilePath -> [String] -> IO ()
runMechanismB out names=do
  createDirectoryIfMissing True out
  rowsOut<-forM instancesB $ \ins->do
    let label=show (ibFamily ins)++"-"++show (ibSeed ins); task=instanceTaskB ins; ex=expectedB (ibFamily ins)
    writeFile (out </> (label++".data.json")) (objectJSON
      [("note",jsonString (ibNote ins)),("train",arrayJSON [objectJSON [("input",show (rows x)),("output",show (rows y))] | (x,y)<-ibTrain ins])
      ,("heldout",objectJSON [("input",show (rows (fst (ibHeld ins)))),("output",show (rows (snd (ibHeld ins))))])
      ,("expected",objectJSON [("e5_status",jsonString (show (exStatus ex))),("program_kind",jsonString (exKind ex)),("heldout_prediction_exact",boolJSON (exHeldout ex)),("extra",jsonString (exExtra ex))])])
    forM names $ \name->do
      cfg<-maybe (error ("unknown configuration "++name)) pure (lookup name namedConfigsE5)
      start<-getMonotonicTimeNSec
      let f=frontSearch SafeOnline cfg (training task)
      finished<-timeout 180000000 (evaluate (length (show f)))
      end<-getMonotonicTimeNSec
      let secs=fromIntegral (end-start)/1e9 :: Double
          g=graph f
          e5=outputBindingRun g
          e4=outputSkeletonRun g
          prog=program f
          kind=case prog of Nothing->"none"; Just p->case progBound p of Just bp->boundProgramKind bp; Nothing->if progRegion p/=Nothing then "region_program" else if progContentFirst p/=Nothing then "content_first" else "legacy"
          -- prediction from the heldout INPUT only; the heldout OUTPUT is read here, by the scorer, afterwards
          prediction=fmap (\p->runProgram p (fst (ibHeld ins))) prog
          heldExact=prediction==Just (Right (snd (ibHeld ins)))
          e5Status=fmap brStatus e5
          isE5=bcEnabled (outputBinding cfg)
          matches=if isE5 then (e5Status==Just (exStatus ex)) && (kind==exKind ex || (exKind ex=="none" && kind/="bound_output_skeleton" && kind/="input_object_map")) && heldExact==exHeldout ex && extraHolds (ibFamily ins) e5 else True
          json=if not (isJust finished) then objectJSON [("family",jsonString (show (ibFamily ins))),("seed",show (ibSeed ins)),("config",jsonString name),("status",jsonString "timeout")]
               else objectJSON [("family",jsonString (show (ibFamily ins))),("seed",show (ibSeed ins)),("config",jsonString name)
                 ,("status",jsonString (if trainExactOf task f then "train_exact" else "no_fit")),("train_exact",boolJSON (trainExactOf task f)),("seconds",show secs)
                 ,("search_work",show (metric "search_work" g)),("program_kind",jsonString kind),("program",maybe "null" (jsonString . show) prog)
                 ,("heldout_prediction_exact",boolJSON heldExact),("heldout_prediction",maybe "null" (either (jsonString . ("error: "++)) (show . rows)) prediction)
                 ,("expected",objectJSON [("e5_status",jsonString (show (exStatus ex))),("program_kind",jsonString (exKind ex)),("heldout_prediction_exact",boolJSON (exHeldout ex)),("extra",jsonString (exExtra ex))])
                 ,("e5_status",maybe "null" (jsonString . show) e5Status),("e5_reason",maybe "null" (jsonString . brReason) e5)
                 ,("e5_extra_predicate",jsonString (exExtra ex)),("e5_extra_holds",boolJSON (extraHolds (ibFamily ins) e5)),("e5_matches_expectation",if isE5 then boolJSON matches else "null")
                 ,("e4_status",maybe "null" (jsonString . statusText . irStatus) e4)
                 ,("e5_metrics",objectJSON [(k,show (metric k g)) | k<-e5MetricNames])
                 ,("output_binding",maybe "null" bindResultJSON e5)
                 ,("prediction_ready",boolJSON (fromMaybe False (fmap ((==InputProgramTrainExact) . brStatus) e5)))]
      writeFile (out </> (label++"-"++name++".json")) json
      putStrLn (label++" "++name++(if isJust finished then " train="++show (trainExactOf task f)++" kind="++kind++" e5="++maybe "off" show e5Status++" held="++show heldExact++(if isE5 then " expect_ok="++show matches else "") else " timeout"))
      pure json
  writeFile (out </> "matrix.json") (arrayJSON (map arrayJSON rowsOut))
