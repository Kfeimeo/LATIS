-- LATIS Stage E5-A: input-side typed binding of the E4 output skeleton.
--
--   E4 gives Q and, per training output j, theta_j^O with Render(Q, theta_j^O) == O_j.
--   E5-A synthesises, for every INDEPENDENT hole h of Q, an input-only expression
--   f_h : InputGrid -> Either Error value  with  f_h(I_j) == theta_j^O(h) for every j,
--   and freezes BoundOutputProgram { Q, f }.  runBoundOutputProgram takes ONE Grid.
--
-- Typed input expressions (a small, finite grammar; every constructor is
-- evaluated on the input grid only):
--   IntX  ::= XConst n | XCanvasW | XCanvasH | XObjectCount view | XColourCount
--           | XObj view sel attr | XRegion view selector rattr | XAdd IntX k | XSub IntX IntX | XMod2 IntX
--   ColX  ::= KConst c | KObj view sel | KBackground view | KMostFrequent | KLeastFrequent
--   sel   ::= OnlyObject | LargestObject | SmallestObject | ObjectOfColour c     (unique or Left)
--   attr  ::= X | Y | Right | Bottom | Width | Height | Area
-- Frames: X-coordinates, Y-coordinates, X-lengths, Y-lengths, counts, colours.
-- A hole's frame comes from its structural role; an expression binds a hole
-- only when the frames are compatible (x never meets y; counts are unitless).
--
-- Observed hole columns (E4 skeleton bindings) are the FITTING TARGET only:
-- the frozen program carries no observed value, case index or training grid.
module Synthesis.Collection.Output.Binding
  ( Frame(..), ObjSel(..), ObjAttr(..), RegAttr(..), IntX(..), ColX(..), InputCtx(..), ObjInfo(..), ViewInfo(..), inputCtx
  , evalIntX, evalColX, frameOfIntX, holeFrame, compatibleFrame, intXText, colXText, intXJSON, colXJSON, intXCost, colXCost
  , BindConfig(..), bindOff, bindOn, BindStatus(..), HoleBinding(..), BindResult(..), bindSkeleton, bindTask, bindResultJSON, bindStatusText, bindStatusCode, e5MetricNames, e5Metrics, intCandidates, colCandidates
  , BoundOutputProgram(..), ProgramBody(..), runBoundOutputProgram, boundProgramJSON, boundProgramText, boundProgramKind
  , LiftWitness(..), liftChain, liftWitnessJSON, e5BindVersion
  , jointCost, strictFrame
  ) where

import Latent.Grid
import Synthesis.Collection.Geometry.View (ViewId(..), viewText)
import Synthesis.Collection.Geometry.Cover (Rect(..))
import Synthesis.Collection.Region.Program (RegionSelector(..), selectorText, resolveSelector, SelectorOutcome(..), enumerateSelectors)
import Synthesis.Collection.Region.Partition (RegionNode(..), regionBoundsOf)
import Synthesis.Collection.Output.Template
import Synthesis.Collection.Output.InputCtx
import Synthesis.Collection.Output.MapConstruct
import Synthesis.Collection.Output.Induce (Skeleton(..), InduceResult(..), skeletonJSON)
import Synthesis.Collection.Output.StructuralHoles
import Synthesis.Collection.Diagnostics (jstr, jobj, jarr, jbool, jmaybe, stableHash, timedForce)
import qualified Data.Map.Strict as M
import Data.List (sortOn, isPrefixOf, isSuffixOf, nubBy, nub, foldl')
import Data.Maybe (listToMaybe)

e5BindVersion :: String
e5BindVersion="E5-bound-program-v1: IntX{Const,CanvasW,CanvasH,ObjectCount,ColourCount,Obj(sel,attr),Region(sel,rattr),Add k,Sub,Mod2} ColX{Const,Obj,Background,MostFrequent,LeastFrequent}; frames X/Y/LenX/LenY/Count/Colour"

-- ---------------------------------------------------------------- types

data Frame = FX | FY | FLenX | FLenY | FCount | FColour deriving (Eq,Ord,Show)
data ObjAttr = AttrX | AttrY | AttrRight | AttrBottom | AttrWidth | AttrHeight | AttrArea deriving (Eq,Ord,Show,Enum,Bounded)
data RegAttr = RAttrX | RAttrY | RAttrWidth | RAttrHeight | RAttrObjects deriving (Eq,Ord,Show,Enum,Bounded)
data IntX = XConst Int | XCanvasW | XCanvasH | XObjectCount ViewId | XColourCount | XObj ViewId ObjSel ObjAttr | XRegion ViewId RegionSelector RegAttr
          | XAdd IntX Int | XSub IntX IntX | XMod2 IntX deriving (Eq,Ord,Show)
data ColX = KConst Int | KObj ViewId ObjSel | KBackground ViewId | KMostFrequent | KLeastFrequent deriving (Eq,Ord,Show)

-- ---------------------------------------------------------------- evaluation (input only)

attrOf :: ObjAttr -> ObjInfo -> Int
attrOf a o=case a of AttrX->oiX o; AttrY->oiY o; AttrRight->oiX o+oiW o-1; AttrBottom->oiY o+oiH o-1; AttrWidth->oiW o; AttrHeight->oiH o; AttrArea->oiArea o
regionAttr :: RegAttr -> RegionNode -> Either String Int
regionAttr a n=case (a,regionBoundsOf n) of
  (RAttrObjects,_)->Right (length (rnObjects n))
  (_,Nothing)->Left "empty region"
  (RAttrX,Just b)->Right (rx0 b); (RAttrY,Just b)->Right (ry0 b); (RAttrWidth,Just b)->Right (rx1 b-rx0 b+1); (RAttrHeight,Just b)->Right (ry1 b-ry0 b+1)

evalIntX :: InputCtx -> IntX -> Either String Int
evalIntX ctx e=case e of
  XConst n->Right n
  XCanvasW->Right (icW ctx)
  XCanvasH->Right (icH ctx)
  XObjectCount v->length . viObjects <$> viewInfo ctx v
  XColourCount->Right (length (icColourFreq ctx))
  XObj v sel a->do vi<-viewInfo ctx v; o<-selectObj vi sel; Right (attrOf a o)
  XRegion v sel a->do
    vi<-viewInfo ctx v; t<-viTree vi
    case resolveSelector sel t of
      SelOK n->regionAttr a n
      SelRootUnsplit _->Left (selectorText sel++": root not split")
      SelEmpty what _->Left (what++": empty")
      SelNonUnique what ids->Left (what++": not unique "++show ids)
      SelTie what x y->Left (what++": tie "++show (x,y))
      SelNoRoot->Left "no root"
  XAdd a k->(+k) <$> evalIntX ctx a
  XSub a b->(-) <$> evalIntX ctx a <*> evalIntX ctx b
  XMod2 a->(`mod` 2) <$> evalIntX ctx a
evalColX :: InputCtx -> ColX -> Either String Int
evalColX ctx e=case e of
  KConst c->Right c
  KObj v sel->do vi<-viewInfo ctx v; o<-selectObj vi sel; Right (oiColour o)
  KBackground v->do vi<-viewInfo ctx v; maybe (Left ("view "++viewText v++" has no background colour")) Right (viBackground vi)
  KMostFrequent->case icColourFreq ctx of ((c,n):(_,m):_) | n>m->Right c; [(c,_)]->Right c; _->Left "most frequent colour is a tie"
  KLeastFrequent->case reverse (icColourFreq ctx) of ((c,n):(_,m):_) | n<m->Right c; [(c,_)]->Right c; _->Left "least frequent colour is a tie"

-- ---------------------------------------------------------------- frames

frameOfIntX :: IntX -> Maybe Frame
frameOfIntX e=case e of
  XConst _->Just FCount
  XCanvasW->Just FLenX; XCanvasH->Just FLenY
  XObjectCount _->Just FCount; XColourCount->Just FCount
  XObj _ _ a->Just (case a of AttrX->FX; AttrRight->FX; AttrY->FY; AttrBottom->FY; AttrWidth->FLenX; AttrHeight->FLenY; AttrArea->FCount)
  XRegion _ _ a->Just (case a of RAttrX->FX; RAttrY->FY; RAttrWidth->FLenX; RAttrHeight->FLenY; RAttrObjects->FCount)
  XAdd a _->frameOfIntX a
  XSub a b->do fa<-frameOfIntX a; fb<-frameOfIntX b
               case (fa,fb) of
                 (FX,FX)->Just FLenX; (FY,FY)->Just FLenY; (FLenX,FLenX)->Just FLenX; (FLenY,FLenY)->Just FLenY; (FX,FLenX)->Just FX; (FLenX,FX)->Just FX; (FY,FLenY)->Just FY; (FLenY,FY)->Just FY
                 (FCount,FCount)->Just FCount; _->Nothing
  XMod2 _->Just FCount
-- Frame of a hole from its E4 structural role.
holeFrame :: HoleType -> String -> Frame
holeFrame HColour _=FColour
holeFrame HInt role
  | "canvas/width" `isPrefixOf` role = FLenX
  | "canvas/height" `isPrefixOf` role = FLenY
  | "/x" `isSuffixOf` role || "/dx" `isSuffixOf` role = if "/dx" `isSuffixOf` role then FLenX else FX
  | "/y" `isSuffixOf` role || "/dy" `isSuffixOf` role = if "/dy" `isSuffixOf` role then FLenY else FY
  | "/count" `isSuffixOf` role = FCount
  | "/rect/0" `isSuffixOf` role || "/rect/2" `isSuffixOf` role = FLenX
  | "/rect/1" `isSuffixOf` role || "/rect/3" `isSuffixOf` role = FLenY
  | otherwise = FCount
compatibleFrame :: Frame -> Frame -> Bool
compatibleFrame hole expr=case (hole,expr) of
  (_,FCount)->hole `elem` [FCount,FLenX,FLenY]      -- a count / parity may be a length or a count, never a coordinate
  (FX,FX)->True; (FX,FLenX)->True; (FLenX,FLenX)->True; (FLenX,FX)->True
  (FY,FY)->True; (FY,FLenY)->True; (FLenY,FLenY)->True; (FLenY,FY)->True
  (FCount,_)->expr/=FColour
  (FColour,FColour)->True
  _->False

-- ---------------------------------------------------------------- text / JSON / cost

intXText :: IntX -> String
intXText e=case e of
  XConst n->show n; XCanvasW->"CanvasW"; XCanvasH->"CanvasH"; XObjectCount v->"ObjectCount@"++shortView v; XColourCount->"ColourCount"
  XObj v s a->selText s++"@"++shortView v++"."++drop 4 (show a); XRegion v s a->"Region("++selectorText s++")@"++shortView v++"."++drop 5 (show a)
  XAdd a k->"("++intXText a++(if k>=0 then "+" else "")++show k++")"; XSub a b->"("++intXText a++" - "++intXText b++")"; XMod2 a->"("++intXText a++" mod 2)"
colXText :: ColX -> String
colXText e=case e of KConst c->"colour "++show c; KObj v s->"colourOf("++selText s++"@"++shortView v++")"; KBackground v->"background@"++shortView v; KMostFrequent->"mostFrequentColour"; KLeastFrequent->"leastFrequentColour"
intXJSON :: IntX -> String
intXJSON e=case e of
  XConst n->jobj [("kind",jstr "Const"),("value",show n)]
  XCanvasW->jobj [("kind",jstr "CanvasW")]; XCanvasH->jobj [("kind",jstr "CanvasH")]
  XObjectCount v->jobj [("kind",jstr "ObjectCount"),("view",jstr (viewText v))]; XColourCount->jobj [("kind",jstr "ColourCount")]
  XObj v s a->jobj [("kind",jstr "Obj"),("view",jstr (viewText v)),("selector",jstr (selText s)),("attr",jstr (drop 4 (show a)))]
  XRegion v s a->jobj [("kind",jstr "Region"),("view",jstr (viewText v)),("selector",jstr (selectorText s)),("attr",jstr (drop 5 (show a)))]
  XAdd a k->jobj [("kind",jstr "Add"),("arg",intXJSON a),("k",show k)]; XSub a b->jobj [("kind",jstr "Sub"),("left",intXJSON a),("right",intXJSON b)]; XMod2 a->jobj [("kind",jstr "Mod2"),("arg",intXJSON a)]
colXJSON :: ColX -> String
colXJSON e=case e of
  KConst c->jobj [("kind",jstr "Const"),("value",show c)]; KObj v s->jobj [("kind",jstr "ObjColour"),("view",jstr (viewText v)),("selector",jstr (selText s))]
  KBackground v->jobj [("kind",jstr "Background"),("view",jstr (viewText v))]; KMostFrequent->jobj [("kind",jstr "MostFrequent")]; KLeastFrequent->jobj [("kind",jstr "LeastFrequent")]
-- Binding cost (frozen): constant 1; canvas/count atoms 2; object/region atoms 3 (+1 for a colour parameter); Add +1; Sub = 1 + both; Mod2 +1.
intXCost :: IntX -> Int
intXCost e=case e of
  XConst _->1; XCanvasW->2; XCanvasH->2; XObjectCount _->2; XColourCount->2
  XObj _ (ObjectOfColour _) _->4; XObj _ _ _->3; XRegion _ (SelContentWithColor _) _->4; XRegion _ (SelContentWithObjectCount _) _->4; XRegion _ _ _->3
  XAdd a _->1+intXCost a; XSub a b->1+intXCost a+intXCost b; XMod2 a->1+intXCost a
colXCost :: ColX -> Int
colXCost e=case e of KConst _->1; KObj _ (ObjectOfColour _)->4; KObj _ _->3; KBackground _->2; KMostFrequent->2; KLeastFrequent->2

-- ---------------------------------------------------------------- the bound program

data ProgramBody = SkeletonBody SceneT (M.Map HoleId IntX) (M.Map HoleId ColX) | MapBody MapProgram deriving (Eq,Show)
data BoundOutputProgram = BoundOutputProgram { bopBody :: ProgramBody, bopSkeletonId :: String, bopProvenance :: String } deriving (Eq,Show)

-- ONE input grid; no output, no case index, no observed values.
runBoundOutputProgram :: BoundOutputProgram -> Grid -> Either String Grid
runBoundOutputProgram prog g=case bopBody prog of
  SkeletonBody sc ints cols->do
    -- E5 Frozen retains its exact runtime. New programs carry a typed contract;
    -- validate roots and scopes before evaluating integer observations.
    if "E51/" `isPrefixOf` bopProvenance prog then validateFrames ("E51/strict" `isPrefixOf` bopProvenance prog) sc ints cols else Right ()
    let ctx=inputCtx g
    bi<-traverse (\e->evalIntX ctx e) ints
    bc<-traverse (\e->evalColX ctx e) cols
    r<-renderScene sc (M.union bi bc)
    Right (rdGrid r)
  MapBody mp->runMapProgram mp g

validateFrames :: Bool -> SceneT -> M.Map HoleId IntX -> M.Map HoleId ColX -> Either String ()
validateFrames strict sc ints cols=do
  let os=occurrences sc; ih=nub [ocHole o | o<-os,ocType o==HInt]; ch=nub [ocHole o | o<-os,ocType o==HColour]
  if any (`M.member` cols) ih || any (`M.member` ints) ch || any (not . (`M.member` ints)) ih || any (not . (`M.member` cols)) ch
    then Left "E51 typed hole scope conflict" else Right ()
  mapM_ (check os) ih
  where
    check os h=
      let uses=[o | o<-os,ocHole o==h,ocType o==HInt]
          root=head uses
          e=ints M.! h
          f=holeFrame HInt (ocPath root)
          ok=if strict then strictFrame f e && length (nub (map (structuralKey sc) uses))==1 else maybe False (compatibleFrame f) (frameOfIntX e)
      in if ok then Right () else Left ("E51 illegal frame or coupling at ?"++show h++" "++ocPath root)
boundProgramKind :: BoundOutputProgram -> String
boundProgramKind p=case bopBody p of SkeletonBody{}->"bound_output_skeleton"; MapBody{}->"input_object_map"

boundProgramText :: BoundOutputProgram -> String
boundProgramText p=case bopBody p of
  SkeletonBody sc ints cols->"BoundOutput { "++sceneTText sc++" } where "++concat [ "?"++show h++" := "++intXText e++"; " | (h,e)<-M.toList ints]++concat ["?"++show h++" := "++colXText e++"; " | (h,e)<-M.toList cols]
  MapBody mp->"BoundOutput { "++mapProgramText mp++" }"
boundProgramJSON :: BoundOutputProgram -> String
boundProgramJSON p=case bopBody p of
  SkeletonBody sc ints cols->jobj [("program",jstr "BoundOutputProgram"),("version",jstr e5BindVersion),("body",jstr "SkeletonBody"),("skeleton",sceneTJSON sc)
    ,("int_bindings",jarr [jobj [("hole",show h),("expr",intXJSON e),("text",jstr (intXText e)),("cost",show (intXCost e))] | (h,e)<-M.toList ints])
    ,("colour_bindings",jarr [jobj [("hole",show h),("expr",colXJSON e),("text",jstr (colXText e)),("cost",show (colXCost e))] | (h,e)<-M.toList cols])
    ,("skeleton_id",jstr (bopSkeletonId p)),("provenance",jstr (bopProvenance p)),("text",jstr (boundProgramText p))
    ,("inputs_only",jbool True),("note",jstr "runBoundOutputProgram :: BoundOutputProgram -> Grid -> Either String Grid; contains no observed value, case index or training grid")]
  MapBody mp->jobj [("program",jstr "BoundOutputProgram"),("version",jstr e5BindVersion),("body",jstr "MapBody"),("map",mapProgramJSON mp),("skeleton_id",jstr (bopSkeletonId p)),("provenance",jstr (bopProvenance p)),("text",jstr (boundProgramText p)),("inputs_only",jbool True)]

-- ---------------------------------------------------------------- binding search

data BindConfig = BindConfig
  { bcEnabled :: Bool, bcOutputFirstOnly :: Bool, bcMapEnabled :: Bool, bcMinimalLift :: Bool, bcConstantFirst :: Bool, bcInputPrecheck :: Bool
  , bcCandidateBudget :: Int      -- candidate evaluations per hole (each = all training inputs)
  , bcAlternativeBindings :: Int  -- extra fitting bindings kept per hole for diagnostics
  , bcSkeletonAlternatives :: Int -- E4 alternative skeletons tried after the best one
  , bcMapBudget :: Int            -- map programs rendered (each = all training cases)
  , bcAddRange :: Int             -- |k| of XAdd
  , bcStructuralHoles :: Bool, bcJointReferents :: Bool, bcStructuralPrior :: Bool, bcMapSafePrune :: Bool
  } deriving (Eq,Show)
bindOff, bindOn :: BindConfig
bindOff=BindConfig False False False True True True 20000 2 6 3000 3 False False False False
bindOn=BindConfig True False False True True True 20000 2 6 3000 3 False False False False

data BindStatus = InputProgramTrainExact | InputBindingsComplete | UnboundHole | InputFeatureUnavailable | BindingConflict | RenderInvalid | RenderedNoFit | BudgetTruncated | OutputStructureUnavailable | NotAttempted deriving (Eq,Show)
data HoleBinding = HoleBinding { hbHole :: HoleId, hbType :: HoleType, hbFrame :: Frame, hbRole :: String, hbObserved :: [(Int,Int)], hbChosen :: Maybe String, hbAlternatives :: [String], hbEvaluated :: Int, hbPrechecked :: Int, hbStatus :: String, hbInputValues :: [(Int,Either String Int)] } deriving (Eq,Show)
data BindResult = BindResult
  { brStatus :: BindStatus, brReason :: String, brProgram :: Maybe BoundOutputProgram, brHoles :: [HoleBinding], brSkeletonTried :: Int, brSkeletonIndex :: Maybe Int
  , brRender :: [(Int,Bool)], brEvaluations :: Int, brPrechecked :: Int, brCandidatesGenerated :: Int, brTruncated :: Bool, brLifts :: [LiftWitness], brConflicts :: [String]
  , brMap :: Maybe MapFit, brSkeletonStatus :: String, brSkeletonBinding :: Maybe BindStatus
  , brE51 :: String, brJointPartials :: Int, brJointPrograms :: Int } deriving (Eq,Show)

-- Selector precheck: a (view, selector) that is not unique on some input invalidates every attribute candidate at once.
selectorValid :: [InputCtx] -> ViewId -> ObjSel -> Bool
selectorValid ctxs v s=all (\c->either (const False) (const True) (viewInfo c v >>= \vi->selectObj vi s)) ctxs
regionSelectorValid :: [InputCtx] -> ViewId -> RegionSelector -> Bool
regionSelectorValid ctxs v s=all (\c->either (const False) (const True) (viewInfo c v >>= viTree >>= \t->case resolveSelector s t of SelOK _->Right (); _->Left "x")) ctxs

intCandidates :: BindConfig -> [InputCtx] -> Frame -> [Int] -> ([IntX],Int)
intCandidates cfg ctxs frame ys=
  let views=legalViewsOf ctxs; colours=commonColoursOf ctxs
      consts=[XConst (head ys) | all (==head ys) ys]
      sels=[OnlyObject,LargestObject,SmallestObject]++[ObjectOfColour c | c<-colours]
      rsels=enumerateSelectors colours
      (objAtoms,pre)=if bcInputPrecheck cfg
        then let ok=[(v,s) | v<-views, s<-sels, selectorValid ctxs v s]; bad=[(v,s) | v<-views, s<-sels, not (selectorValid ctxs v s)]
                 okR=[(v,s) | v<-views, s<-rsels, s/=SelRoot, regionSelectorValid ctxs v s]; badR=[(v,s) | v<-views, s<-rsels, s/=SelRoot, not (regionSelectorValid ctxs v s)]
             in ([XObj v s a | (v,s)<-ok, a<-[minBound..maxBound]]++[XRegion v s a | (v,s)<-okR, a<-[minBound..maxBound]],length bad*length [minBound..maxBound::ObjAttr]+length badR*length [minBound..maxBound::RegAttr])
        else ([XObj v s a | v<-views, s<-sels, a<-[minBound..maxBound]]++[XRegion v s a | v<-views, s<-rsels, s/=SelRoot, a<-[minBound..maxBound]],0)
      atoms=[XCanvasW,XCanvasH,XColourCount]++[XObjectCount v | v<-views]++objAtoms
      fits f=maybe False (compatibleFrame frame) (frameOfIntX f)
      layer1=filter fits atoms
      layer2=[XAdd a k | a<-layer1, k<-[-(bcAddRange cfg)..bcAddRange cfg], k/=0]++[XMod2 a | a<-atoms, fits (XMod2 a)]
      layer3=[XSub a b | a<-atoms, b<-atoms, a/=b, fits (XSub a b)]
      ordered=if bcConstantFirst cfg then consts++sortOn intXCost (layer1++layer2++layer3) else sortOn intXCost (layer1++layer2++layer3)++consts
  in (ordered,pre)
colCandidates :: BindConfig -> [InputCtx] -> [Int] -> ([ColX],Int)
colCandidates cfg ctxs ys=
  let views=legalViewsOf ctxs; colours=commonColoursOf ctxs
      consts=[KConst (head ys) | all (==head ys) ys]
      sels=[OnlyObject,LargestObject,SmallestObject]++[ObjectOfColour c | c<-colours]
      (objs,pre)=if bcInputPrecheck cfg then ([KObj v s | v<-views, s<-sels, selectorValid ctxs v s],length [() | v<-views, s<-sels, not (selectorValid ctxs v s)]) else ([KObj v s | v<-views, s<-sels],0)
      atoms=[KBackground v | v<-views]++[KMostFrequent,KLeastFrequent]++objs
      ordered=if bcConstantFirst cfg then consts++sortOn colXCost atoms else sortOn colXCost atoms++consts
  in (ordered,pre)

-- E51 never treats a coordinate as a local shape bound without a relative
-- expression. Literals are context typed. The original E5 branch is retained.
strictFrame :: Frame -> IntX -> Bool
strictFrame _ (XConst _)=True
strictFrame f e=case strictIntFrame e of
  Just g | f==g->True
  Just FCount->f `elem` [FCount,FLenX,FLenY]
  _->False

-- The E5 compatibility interpreter remains unchanged. Strict candidates must
-- type-check EVERY operand, including inside parity, before evaluation.
-- A length minus an absolute position has no geometric result frame.
strictIntFrame :: IntX -> Maybe Frame
strictIntFrame e=case e of
  XAdd a _->strictIntFrame a
  XMod2 a->strictIntFrame a >> Just FCount
  XSub a b->do
    fa<-strictIntFrame a; fb<-strictIntFrame b
    case (fa,fb) of
      (FLenX,FX)->Nothing
      (FLenY,FY)->Nothing
      _->frameOfIntX (XSub a b)
  _->frameOfIntX e

intDependencies :: IntX -> [String]
intDependencies e=case e of
  XObj v s _->[show (v,s)]; XRegion v s _->[show (v,s)]
  XAdd a _->intDependencies a; XSub a b->nub (intDependencies a++intDependencies b); XMod2 a->intDependencies a
  _->[]
colDependencies :: ColX -> [String]
colDependencies e=case e of KObj v s->[show (v,s)]; KBackground v->[show v++"/background"]; _->[]

-- Expose one best AST for every dependency source before filling with further
-- ASTs. Equal value signatures never collapse an intensional alternative.
diversify :: (Eq a,Ord k) => (a -> k) -> (a -> Int) -> [a] -> [a]
diversify deps cost xs=nub (nubBy (\a b->deps a==deps b) ordered++ordered)
  where ordered=sortOn cost xs

intNodes :: IntX -> [IntX]
intNodes e=e:case e of XAdd a _->intNodes a; XSub a b->intNodes a++intNodes b; XMod2 a->intNodes a; _->[]
nodeCost :: IntX -> Int
nodeCost e=case e of XAdd{}->1; XSub{}->1; XMod2{}->1; _->intXCost e

-- Fixed integer weights, frozen before heldout scoring. The selector affinity
-- is a soft dependency prior, not a claim of causal identification.
jointCost :: Bool -> SceneT -> [HoleInfo] -> M.Map HoleId IntX -> M.Map HoleId ColX -> [(String,Int)]
jointCost prior sc hs ints cols=
  [("scene",templateCost sc),("unique_input_dag",sum (map nodeCost (nub (concatMap intNodes (M.elems ints))))+sum (map colXCost (nub (M.elems cols))))
  ,("selectors",length (nub (concatMap intDependencies (M.elems ints)++concatMap colDependencies (M.elems cols))))
  ,("frame_conversions",if prior then 12*length [() | h<-hs,Just e<-[M.lookup (hiId h) ints],not (strictFrame (holeFrame (hiType h) (hiRole h)) e)] else 0)
  ,("cross_role_reads",if prior then 6*sum [length [d | d<-intDependencies e,not (d `elem` anchors role)] | h<-hs,let role=takeWhile (/='/') (hiRole h),Just e<-[M.lookup (hiId h) ints],not (null (anchors role))] else 0)
  ,("unjustified_coupling",if prior then 8*sum [max 0 (length (nub [structuralKey sc o | o<-occurrences sc,ocHole o==hiId h])-1) | h<-hs] else 0)]
  where
    anchors role=nub [d | h<-hs,takeWhile (/='/') (hiRole h)==role,any (`isSuffixOf` hiRole h) ["/x","/y"],Just e<-[M.lookup (hiId h) ints],d<-intDependencies e]

-- Fit one hole. E5 uses FirstFit; E51 retains a diverse bounded frontier.
fitHole :: BindConfig -> [InputCtx] -> HoleInfo -> (Either (Maybe IntX,[IntX]) (Maybe ColX,[ColX]),Int,Int,Int,Bool)   -- (result, evaluated, prechecked, generated, truncated)
fitHole cfg ctxs h=
  let ys=map snd (hiValues h)
      frame=holeFrame (hiType h) (hiRole h)
      budget=bcCandidateBudget cfg
  in case hiType h of
       HInt->
         let (cands,pre)=intCandidates cfg ctxs frame ys
             tryC c=and [evalIntX ctx c==Right y | (ctx,y)<-zip ctxs ys]
             cap=if bcJointReferents cfg then 24 else 2+bcAlternativeBindings cfg
             quota=if bcJointReferents cfg then min budget 2048 else 0
             scan n acc [] _=(acc,n,False)
             scan n acc (c:cs) remaining
               | n>=budget = (acc,n,True)
               | bcJointReferents cfg && n>=quota && length acc>=cap = (acc,n,True)
               | bcStructuralHoles cfg && not (strictFrame frame c) = scan (n+1) acc cs (remaining-1)
               | tryC c = if not (bcJointReferents cfg) && length acc>=1+bcAlternativeBindings cfg then (acc++[c],n+1,False) else scan (n+1) (acc++[c]) cs (remaining-1)
               | otherwise = scan (n+1) acc cs (remaining-1)
             (fitsC,evals,trunc)=scan 0 [] cands (length cands)
             diverse=if bcJointReferents cfg then take 24 (diversify intDependencies intXCost fitsC) else fitsC
         in (Left (listToMaybe diverse,drop 1 diverse),evals,pre,length cands,if bcJointReferents cfg then trunc else trunc && null fitsC)
       HColour->
         let (cands,pre)=colCandidates cfg ctxs ys
             tryC c=and [evalColX ctx c==Right y | (ctx,y)<-zip ctxs ys]
             scan n acc [] =(acc,n,False)
             scan n acc (c:cs) | n>=budget=(acc,n,True) | tryC c=if not (bcJointReferents cfg) && length acc>=1+bcAlternativeBindings cfg then (acc++[c],n+1,False) else scan (n+1) (acc++[c]) cs | otherwise=scan (n+1) acc cs
             (fitsC,evals,trunc)=scan 0 [] cands
         in (Right (listToMaybe fitsC,drop 1 fitsC),evals,pre,length cands,trunc && null fitsC)

-- Two identical training inputs with different observed hole values can never be bound by an input-only expression.
inputConflicts :: [Grid] -> Skeleton -> [String]
inputConflicts inputs sk=
  [ "cases "++show i++" and "++show j++" have identical inputs but different observed values for ?"++show (hiId h)
  | (i,gi)<-zip [0::Int ..] inputs, (j,gj)<-zip [0::Int ..] inputs, i<j, gi==gj, h<-skHoles sk, lookup i (hiValues h)/=lookup j (hiValues h)]

-- Bind one skeleton; the observed columns are read only here (fitting target).
bindOne :: BindConfig -> [(Grid,Grid)] -> [InputCtx] -> Int -> Skeleton -> BindResult
bindOne cfg pairs ctxs idx sk=
  let holes=skHoles sk
      conflicts=inputConflicts (map fst pairs) sk
      rawResults=[(h,fitHole cfg ctxs h) | h<-holes]
      fronts=[[(hiId h,Left c) | c<-maybe [] (:[]) chosen++alts] | (h,(Left (chosen,alts),_,_,_,_))<-rawResults]
             ++[[(hiId h,Right c) | c<-maybe [] (:[]) chosen++alts] | (h,(Right (chosen,alts),_,_,_,_))<-rawResults]
      toMaps entries=(M.fromList [(h,e) | (h,Left e)<-entries],M.fromList [(h,e) | (h,Right e)<-entries])
      score entries=let (is,cs)=toMaps entries in sum (map snd (jointCost (bcStructuralPrior cfg) (skScene sk) holes is cs))
      -- Beam search, 32 partial assignments per layer. No admissible-bound or
      -- global optimum claim; the first legacy joint assignment gets exposure.
      expand (states,visited,deferred) options=
        let next=[st++[op] | st<-states,op<-options]; best=take 32 (sortOn (\e->(score e,show e)) next)
        in (best,visited+length next,deferred+max 0 (length next-length best))
      (beam,partials,deferred)=foldl' expand ([[]],0,0) fronts
      legacyEntries=[head fs | fs<-fronts,not (null fs)]
      assignments=if bcJointReferents cfg then nub (legacyEntries:beam) else [legacyEntries]
      makeProgram entries=let (is,cs)=toMaps entries in BoundOutputProgram (SkeletonBody (skScene sk) is cs) (stableHash (show (canonicalScene (skScene sk)))) ((if bcStructuralHoles cfg then "E51/strict" else "E51/compatibility")++" skeleton #"++show idx++"; bounded joint referents; input only")
      complete entries=length entries==length holes
      replay entries=complete entries && all (\(x,y)->runBoundOutputProgram (makeProgram entries) x==Right y) pairs
      feasible=if bcJointReferents cfg then filter replay assignments else []
      selected=if bcJointReferents cfg then case sortOn (\e->(score e,show e)) feasible of (x:_)->x; []->legacyEntries else legacyEntries
      (selectedInts,selectedCols)=toMaps selected
      results=[(h,(choose h r,ev,pre,gen,tr)) | (h,(r,ev,pre,gen,tr))<-rawResults]
      choose h r=case r of
        Left (c,alts)->let allC=maybe [] (:[]) c++alts; pick=M.lookup (hiId h) selectedInts in Left (pick,[e | e<-allC,Just e/=pick])
        Right (c,alts)->let allC=maybe [] (:[]) c++alts; pick=M.lookup (hiId h) selectedCols in Right (pick,[e | e<-allC,Just e/=pick])
      hb (h,(r,ev,pre,gen,tr))=
        let frame=holeFrame (hiType h) (hiRole h)
            (chosenT,altsT,status)=case r of
              Left (Just c,alts)->(Just (intXText c),map intXText alts,"bound")
              Left (Nothing,_)->(Nothing,[],if tr then "BudgetTruncated" else "InputFeatureUnavailable")
              Right (Just c,alts)->(Just (colXText c),map colXText alts,"bound")
              Right (Nothing,_)->(Nothing,[],if tr then "BudgetTruncated" else "InputFeatureUnavailable")
            vals=case r of
              Left (Just c,_)->[(k,evalIntX ctx c) | (k,ctx)<-zip [0..] ctxs]
              Right (Just c,_)->[(k,evalColX ctx c) | (k,ctx)<-zip [0..] ctxs]
              _->[]
        in HoleBinding (hiId h) (hiType h) frame (hiRole h) (hiValues h) chosenT altsT ev pre status vals
      hbs=map hb results
      ints=M.fromList [(hiId h,c) | (h,(Left (Just c,_),_,_,_,_))<-results]
      cols=M.fromList [(hiId h,c) | (h,(Right (Just c,_),_,_,_,_))<-results]
      evals=sum [ev | (_,(_,ev,_,_,_))<-results]; pre=sum [p | (_,(_,_,p,_,_))<-results]; gen=sum [g | (_,(_,_,_,g,_))<-results]; trunc=or [t | (_,(_,_,_,_,t))<-results]
      allBound=length holes==M.size ints+M.size cols
      prog=if bcStructuralHoles cfg || bcJointReferents cfg || bcMapSafePrune cfg then makeProgram selected else BoundOutputProgram (SkeletonBody (skScene sk) ints cols) (stableHash (show (canonicalScene (skScene sk)))) ("E4 skeleton #"++show idx++" bound by E5-A typed input expressions; "++e5BindVersion)
      renders=[(k,timedForce "e5_render" (either length (length . rows)) (runBoundOutputProgram prog x)) | (k,(x,_))<-zip [0..] pairs]
      ok=[(k,either (const False) (==y) r) | ((k,r),(_,y))<-zip renders pairs]
      lifts=if bcMinimalLift cfg then liftChain sk else []
      status
        | not (null conflicts) && not allBound = BindingConflict
        | not allBound && trunc = BudgetTruncated
        | not allBound = if null holes then UnboundHole else InputFeatureUnavailable
        | all snd ok = InputProgramTrainExact
        | any (\(_,r)->either (const True) (const False) r) renders = RenderInvalid
        | otherwise = RenderedNoFit
      reason=case status of
        InputProgramTrainExact->"every independent hole bound by an input-only expression; Render(Q, B(I_j)) == O_j for every training pair"
        BindingConflict->head conflicts
        BudgetTruncated->"candidate budget exhausted before a fit for hole(s) "++show [hiId h | (h,(r,_,_,_,t))<-results, t, noFit r]
        InputFeatureUnavailable->"no candidate of the binding grammar reproduces hole(s) "++show [hiId h | (h,(r,_,_,_,_))<-results, noFit r]++" on every training input"
        RenderInvalid->"bound program fails to render on case(s) "++show [k | (k,r)<-renders, either (const True) (const False) r]
        RenderedNoFit->"bound program renders but differs from the target on case(s) "++show [k | (k,False)<-ok]
        _->""
      noFit r=case r of Left (Nothing,_)->True; Right (Nothing,_)->True; _->False
      e51=jobj [("structural_holes",jbool (bcStructuralHoles cfg)),("joint_referents",jbool (bcJointReferents cfg)),("structural_prior",jbool (bcStructuralPrior cfg)),("map_safe_prune",jbool (bcMapSafePrune cfg))
        ,("incremental_lift",jstr "NotImplemented"),("lazy_shape",jstr "NotImplemented"),("hole_provenance",couplingJSON sk)
        ,("output_observation_reconstruction",jarr [jobj [("case",show k),("exact",jbool (fmap rdGrid (renderScene (skScene sk) b)==Right y))] | ((k,b),(_,y))<-zip (skBindings sk) pairs])
        ,("algorithm",jstr "diverse per-hole AST frontier, beam width 32; legacy first assignment exposure; bounded visited-prefix optimum only")
        ,("joint_partials_visited",show (if bcJointReferents cfg then partials else 0)),("joint_deferred",show (if bcJointReferents cfg then deferred else 0)),("joint_programs_exposed",show (length assignments)),("joint_complete_programs_validated",show (if bcJointReferents cfg then length (filter complete assignments) else if allBound then 1 else 0))
        ,("binding_evaluation_unit",jstr "candidate visits including strict-frame rejects; exact signature-evaluator invocation count not separately instrumented")
        ,("candidate_status",jstr (if trunc || deferred>0 then "BudgetTruncated/BoundedBest" else "BoundedBest"))
        ,("selected_cost",jobj [(k,show v) | (k,v)<-jointCost (bcStructuralPrior cfg) (skScene sk) holes selectedInts selectedCols])
        ,("first_fit_program",boundProgramJSON (makeProgram legacyEntries))
        ,("feasible_alternatives",jarr [jobj [("program",boundProgramJSON (makeProgram e)),("cost",show (score e))] | e<-take 3 (sortOn score feasible)])
        ,("referent_frontier",jarr [jobj [("hole",show (hiId h)),("train_signature",jarr [show v | (_,v)<-hiValues h]),("candidates",case r of
             Left (c,alts)->jarr [jobj [("expr_ast",intXJSON e),("frame",jstr (show (frameOfIntX e))),("dependencies",jarr (map jstr (intDependencies e))),("cost",show (intXCost e))] | e<-maybe [] (:[]) c++alts]
             Right (c,alts)->jarr [jobj [("expr_ast",colXJSON e),("frame",jstr "Colour"),("dependencies",jarr (map jstr (colDependencies e))),("cost",show (colXCost e))] | e<-maybe [] (:[]) c++alts])] | (h,(r,_,_,_,_))<-rawResults])]
  in BindResult status reason (if allBound then Just prog else Nothing) hbs 1 (Just idx) ok evals pre gen trunc lifts conflicts Nothing "" Nothing (if bcStructuralHoles cfg || bcJointReferents cfg || bcMapSafePrune cfg then e51 else "null") (if bcJointReferents cfg then partials else 0) (if bcJointReferents cfg then length (filter complete assignments) else 0)

-- Try the best E4 skeleton, then its alternatives (bounded): the first InputProgramTrainExact wins.
bindSkeleton :: BindConfig -> [(Grid,Grid)] -> InduceResult -> BindResult
bindSkeleton cfg pairs ir=
  let ctxs=map (inputCtx . fst) pairs
      prep=if bcConstantFirst cfg then id else liftAllLiterals (length pairs)
      -- the same (scene, observed columns) can come from several E4 view assignments: bind each distinct one once
      sameSk a b=canonicalScene (skScene a)==canonicalScene (skScene b) && skBindings a==skBindings b
      originals=map prep (take (1+bcSkeletonAlternatives cfg) (nubBy sameSk (maybe [] (:[]) (irBest ir)++irAlternatives ir)))
      skels=if bcStructuralHoles cfg then concat [[splitSkeleton sk,sk] | sk<-originals] else originals
      results=[bindOne cfg {bcStructuralHoles=bcStructuralHoles cfg && even i} pairs ctxs i sk | (i,sk)<-zip [0..] skels]
      agg r rs=r {brSkeletonTried=length rs,brEvaluations=sum (map brEvaluations rs),brPrechecked=sum (map brPrechecked rs),brCandidatesGenerated=sum (map brCandidatesGenerated rs),brJointPartials=sum (map brJointPartials rs),brJointPrograms=sum (map brJointPrograms rs)
        ,brE51=if brE51 r=="null" then "null" else let i=maybe 0 id (brSkeletonIndex r); original=originals!!(if bcStructuralHoles cfg then i `div` 2 else i)
          in init (brE51 r)++",\"original_hole_provenance\":"++couplingJSON original++",\"original_skeleton\":"++skeletonJSON original++",\"selected_skeleton\":"++skeletonJSON (skels!!i)
             ++",\"compatibility_scheduling_penalty\":"++show (if bcStructuralHoles cfg && bcStructuralPrior cfg && odd i then 64::Int else 0)
             ++",\"structural_splits_enabled\":"++jbool (bcStructuralHoles cfg)
             ++",\"split_candidates_retained\":"++show (if bcStructuralHoles cfg then length originals else 0)
             ++",\"branch_statuses\":"++jarr [jobj [("skeleton_index",jmaybe show (brSkeletonIndex x)),("status",jstr (show (brStatus x))),("evaluations",show (brEvaluations x)),("truncated",jbool (brTruncated x))] | x<-rs]++"}"}
  in case skels of
       []->BindResult OutputStructureUnavailable ("no E4 skeleton to bind ("++show (irStatus ir)++")") Nothing [] 0 Nothing [] 0 0 0 False [] [] Nothing "" Nothing "null" 0 0
       _ | bcJointReferents cfg->case sortOn resultCost [r | r<-results,brStatus r==InputProgramTrainExact] of
             (r:_)->agg r results
             []->agg (head results) results
         | otherwise->case [r | r<-results, brStatus r==InputProgramTrainExact] of
            (r:_)->agg r (takeWhile (\x->brStatus x/=InputProgramTrainExact) results++[r])
            []->agg (head results) results
  where
    resultCost r=case (brSkeletonIndex r,brProgram r) of
      (Just i,Just p)->case bopBody p of
        SkeletonBody sc is cs->sum (map snd (jointCost (bcStructuralPrior cfg) sc [HoleInfo (hbHole h) (hbType h) (hbRole h) (hbObserved h) [] 1 "OutputObserved" "" | h<-brHoles r] is cs)) + if bcStructuralHoles cfg && bcStructuralPrior cfg && odd i then 64 else 0
        _->maxBound
      _->maxBound

-- Task-level entry: E5-A (typed binding of the E4 skeleton) first; when it is
-- not train-exact and E5-B is enabled, the one-layer Map constructions over the
-- input objects.  A Map fit replaces the program but keeps the skeleton
-- diagnostics (brHoles etc.) for the report.
bindTask :: BindConfig -> [(Grid,Grid)] -> InduceResult -> BindResult
bindTask cfg pairs ir=
  let a=timedForce "e51_joint_bind" (\r->brEvaluations r+brJointPartials r+brJointPrograms r) (bindSkeleton cfg pairs ir)
      a'=a {brSkeletonStatus=show (irStatus ir),brSkeletonBinding=Just (brStatus a)}
  in if brStatus a==InputProgramTrainExact || not (bcMapEnabled cfg) then a' else
       let mf=fitMapWith (bcMapSafePrune cfg) (bcMapBudget cfg) (bcAlternativeBindings cfg) pairs
       in case mfProgram mf of
            Just mp->a' {brStatus=InputProgramTrainExact,brReason="E5-B: "++mfReason mf++" (E5-A: "++bindStatusText (brStatus a)++")"
                        ,brProgram=Just (BoundOutputProgram (MapBody mp) (stableHash (show mp)) ("E5-B one-layer Map over input objects; "++mapVersion))
                        ,brRender=[(mwCase w,mwExact w) | w<-mfWitness mf],brMap=Just mf}
            Nothing->a' {brMap=Just mf,brReason=brReason a++"; E5-B: "++mfReason mf}

bindStatusText :: BindStatus -> String
bindStatusText=show
bindStatusCode :: BindStatus -> Int
bindStatusCode st=case st of InputProgramTrainExact->1; InputBindingsComplete->2; UnboundHole->3; InputFeatureUnavailable->4; BindingConflict->5; RenderInvalid->6; RenderedNoFit->7; BudgetTruncated->8; OutputStructureUnavailable->9; NotAttempted->0

e5MetricNames :: [String]
e5MetricNames=words "e5_attempted e5_status_code e5_train_exact e5_structure_work e5_skeletons_tried e5_holes_total e5_holes_bound e5_binding_candidate_count e5_binding_evaluations e5_prechecked_invalid e5_first_fit_candidate_index e5_render_attempts e5_render_exact e5_map_candidates e5_map_rendered e5_map_exact e5_lift_events e5_execution_budget_cut e5_conflicts e5_program_kind e5_selected_after_old_failure"
e5Metrics :: Int -> BindResult -> [(String,Int)]
e5Metrics structureWork r=
  [("e5_attempted",1),("e5_status_code",bindStatusCode (brStatus r)),("e5_train_exact",if brStatus r==InputProgramTrainExact then 1 else 0),("e5_structure_work",structureWork)
  ,("e5_skeletons_tried",brSkeletonTried r),("e5_holes_total",length (brHoles r)),("e5_holes_bound",length [h | h<-brHoles r, hbStatus h=="bound"])
  ,("e5_binding_candidate_count",brCandidatesGenerated r),("e5_binding_evaluations",brEvaluations r),("e5_prechecked_invalid",brPrechecked r)
  ,("e5_first_fit_candidate_index",if brSkeletonBinding r==Just InputProgramTrainExact then brEvaluations r else maybe 0 (maybe 0 id . mfFirstFitIndex) (brMap r))
  ,("e5_render_attempts",length (brRender r)+maybe 0 mfRendered (brMap r)),("e5_render_exact",length [() | (_,True)<-brRender r])
  ,("e5_map_candidates",maybe 0 mfCandidates (brMap r)),("e5_map_rendered",maybe 0 mfRendered (brMap r)),("e5_map_exact",maybe 0 (\m->if mfProgram m/=Nothing then 1 else 0) (brMap r))
  ,("e5_lift_events",length (brLifts r)),("e5_execution_budget_cut",if brTruncated r || maybe False mfTruncated (brMap r) then 1 else 0),("e5_conflicts",length (brConflicts r))
  ,("e5_program_kind",case brProgram r of Nothing->0; Just p->case bopBody p of SkeletonBody{}->1; MapBody{}->2)]

-- Ablation (bcConstantFirst = False): every literal slot of the skeleton is
-- lifted to a fresh hole whose observed column is the constant, and input
-- features are tried BEFORE the constant; the frozen program then prefers an
-- input explanation even where the training outputs never varied.
liftAllLiterals :: Int -> Skeleton -> Skeleton
liftAllLiterals n sk=
  let cs=[0..n-1]
      next0=1+maximum (0:map hiId (skHoles sk))
      fresh st v ty role=let h=fst st in (h,(h+1,snd st++[HoleInfo h ty role [(c,v) | c<-cs] [] 1 "LiteralLifted" "NotAttempted"]))
      goI role e st=case e of ILit v->let (h,st')=fresh st v HInt role in (IHole h,st'); x->(x,st)
      goC role e st=case e of CLit v->let (h,st')=fresh st v HColour role in (CHole h,st'); x->(x,st)
      goS pre s st=case s of
        TRect a b c d->let (a',s1)=goI (pre++"/rect/0") a st; (b',s2)=goI (pre++"/rect/1") b s1; (c',s3)=goI (pre++"/rect/2") c s2; (d',s4)=goI (pre++"/rect/3") d s3 in (TRect a' b' c' d',s4)
        TUnion l r->let (l',s1)=goS (pre++"/left") l st; (r',s2)=goS (pre++"/right") r s1 in (TUnion l' r',s2)
        TDiff l r->let (l',s1)=goS (pre++"/minuend") l st; (r',s2)=goS (pre++"/subtrahend") r s1 in (TDiff l' r',s2)
      goO pre o st=let (sh,s1)=goS (pre++"/shape") (otShape o) st; (c,s2)=goC (pre++"/colour") (otColour o) s1; (x,s3)=goI (pre++"/x") (otX o) s2; (y,s4)=goI (pre++"/y") (otY o) s3 in (TPlace sh c x y,s4)
      goCol (k,col) st=case col of
        TSingle o->let (o',s1)=goO ("object"++show k) o st in (TSingle o',s1)
        TRepeat o cnt (dx,dy)->let (o',s1)=goO ("class"++show k) o st; (cnt',s2)=goI ("class"++show k++"/count") cnt s1; (dx',s3)=goI ("class"++show k++"/dx") dx s2; (dy',s4)=goI ("class"++show k++"/dy") dy s3 in (TRepeat o' cnt' (dx',dy'),s4)
      sc=skScene sk
      (w',s1)=goI "canvas/width" (stW sc) (next0,[])
      (h',s2)=goI "canvas/height" (stH sc) s1
      (bg',s3)=case stBg sc of BgLit v->let (h,st')=fresh s2 v HColour "canvas/background" in (BgHole h,st'); x->(x,s2)
      (cols',s4)=foldl (\(acc,st) kc->let (c',st')=goCol kc st in (acc++[c'],st')) ([],s3) (zip [0::Int ..] (stObjects sc))
      newHoles=snd s4
      extra=M.fromList [(hiId h,v) | h<-newHoles, (_,v)<-take 1 (hiValues h)]
  in sk {skScene=TCanvas w' h' bg' cols', skHoles=skHoles sk++newHoles, skBindings=[(c,M.union b extra) | (c,b)<-skBindings sk]}

-- ---------------------------------------------------------------- MinimalLift witness chain
-- Case-by-case: a slot stays a literal until the first training output whose
-- observed value differs from the value of case 0; that case is the
-- counterexample that lifts exactly this slot to a typed hole (IOff slots lift
-- with their base hole). The prefix template (lifted holes only) is re-rendered
-- on the cases seen so far as the witness check.
data LiftWitness = LiftWitness { lwCase :: Int, lwHole :: HoleId, lwRole :: String, lwOldLiteral :: Int, lwNewValue :: Int, lwPreservedLiterals :: Int, lwPrefixRenders :: [(Int,Bool)], lwCostDelta :: Int } deriving (Eq,Show)
liftChain :: Skeleton -> [LiftWitness]
liftChain sk=
  let holes=skHoles sk
      firstDiff h=case hiValues h of
        ((_,v0):rest)->case [(c,v) | (c,v)<-rest, v/=v0] of ((c,v):_)->Just (c,v0,v); []->Nothing
        []->Nothing
      events=sortOn (\(c,_,_,_)->c) [(c,h,v0,v) | h<-holes, Just (c,v0,v)<-[firstDiff h]]
      liftedBy c=[hiId h | (c',h,_,_)<-events, c'<=c]
      -- template at stage c: holes not yet lifted are frozen to their case-0 literal
      stage c=let frozen=M.fromList [(hiId h,snd (head (hiValues h))) | h<-holes, hiId h `notElem` liftedBy c] in substLits frozen (skScene sk)
      slots=templateSlots (skScene sk)
      wit (c,h,v0,v)=
        let sc=stage c
            before=substLits (M.singleton (hiId h) v0) sc
            check (k,b)=(k,case (renderScene sc b,renderScene (skScene sk) b) of (Right a,Right t)->rdGrid a==rdGrid t; _->False)
            renders=map check [kb | kb@(k,_)<-skBindings sk, k<=c]
        in LiftWitness c (hiId h) (hiRole h) v0 v (slots-length (liftedBy c)) renders (templateCost sc-templateCost before)
  in map wit events
substLits :: M.Map HoleId Int -> SceneT -> SceneT
substLits m sc=
  let ri e=case e of IHole h | Just v<-M.lookup h m->ILit v; IOff h d | Just v<-M.lookup h m->ILit (v+d); x->x
      rc e=case e of CHole h | Just v<-M.lookup h m->CLit v; x->x
      rs s=case s of TRect a b c d->TRect (ri a) (ri b) (ri c) (ri d); TUnion l r->TUnion (rs l) (rs r); TDiff l r->TDiff (rs l) (rs r)
      ro o=TPlace (rs (otShape o)) (rc (otColour o)) (ri (otX o)) (ri (otY o))
      rcol c=case c of TSingle o->TSingle (ro o); TRepeat o n (dx,dy)->TRepeat (ro o) (ri n) (ri dx,ri dy)
  in TCanvas (ri (stW sc)) (ri (stH sc)) (case stBg sc of BgHole h | Just v<-M.lookup h m->BgLit v; x->x) (map rcol (stObjects sc))
liftWitnessJSON :: LiftWitness -> String
liftWitnessJSON w=jobj [("counterexample_case",show (lwCase w)),("hole",show (lwHole w)),("role",jstr (lwRole w)),("old_literal",show (lwOldLiteral w)),("new_value",show (lwNewValue w))
  ,("preserved_literal_slots",show (lwPreservedLiterals w)),("prefix_renders",jarr [jobj [("case_index",show k),("exact",jbool ok)] | (k,ok)<-lwPrefixRenders w]),("cost_delta",show (lwCostDelta w))]

-- ---------------------------------------------------------------- JSON

bindResultJSON :: BindResult -> String
bindResultJSON r=jobj [("status",jstr (show (brStatus r))),("reason",jstr (brReason r)),("prediction_ready",jbool (brStatus r==InputProgramTrainExact))
  ,("e51",brE51 r)
  ,("program",jmaybe boundProgramJSON (brProgram r)),("skeletons_tried",show (brSkeletonTried r)),("skeleton_index",jmaybe show (brSkeletonIndex r))
  ,("holes",jarr [jobj [("hole",show (hbHole h)),("type",jstr (show (hbType h))),("frame",jstr (show (hbFrame h))),("role",jstr (hbRole h)),("observed",jarr [jobj [("case_index",show c),("value",show v)] | (c,v)<-hbObserved h])
      ,("binding",jmaybe jstr (hbChosen h)),("alternatives",jarr (map jstr (hbAlternatives h))),("input_values",jarr [jobj [("case_index",show c),("value",either (\e->jobj [("error",jstr e)]) show v)] | (c,v)<-hbInputValues h])
      ,("evaluated",show (hbEvaluated h)),("prechecked_invalid",show (hbPrechecked h)),("status",jstr (hbStatus h))] | h<-brHoles r])
  ,("construction_witness",jarr [jobj [("case_index",show c),("render_equals_output",jbool ok)] | (c,ok)<-brRender r])
  ,("evaluations",show (brEvaluations r)),("prechecked_invalid",show (brPrechecked r)),("candidates_generated",show (brCandidatesGenerated r)),("budget_truncated",jbool (brTruncated r))
  ,("minimal_lift",jarr (map liftWitnessJSON (brLifts r))),("conflicts",jarr (map jstr (brConflicts r)))
  ,("skeleton_status",jstr (brSkeletonStatus r)),("skeleton_binding_status",jmaybe (jstr . show) (brSkeletonBinding r)),("map",jmaybe mapFitJSON (brMap r))
  ,("program_kind",jstr (maybe "none" boundProgramKind (brProgram r)))
  ,("binding_work",show (brEvaluations r)),("joint_partials_all_skeletons",show (brJointPartials r)),("joint_programs_all_skeletons",show (brJointPrograms r))
  ,("note",jstr "observed values were the fitting target only; the program is executed with the input grid alone")]
