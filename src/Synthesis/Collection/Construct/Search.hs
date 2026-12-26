-- LATIS Stage F0: unified goal-directed search for COMPLETE Scene -> Scene
-- construction programs.
--
-- A candidate is never a bag of independent scalar holes: it is a structural
-- sketch  Family(Selection, Relation, Order, Layout constants, Canvas,
-- Background)  whose unresolved positions are construction slots.  The search
-- expands input-executable nodes (views, predicates, unique selectors, the
-- relation axis, the order) and lets the training OUTPUTS propose the
-- remaining constants (gap, anchor, background) by sound derivation:
--
--   * TightBounds: the canvas of a pack is anchor + extent, so the anchor is
--     dims(O_j) - extent_j; if that difference is not the same non-negative
--     vector on every case, NO program with this prefix is train-exact.
--   * background: the colours of O_j outside the placed pixels must be one
--     colour; otherwise no program with this prefix is train-exact.
--   * (SetObservation only) when the selected bag equals an output bag the
--     observed gap/anchor are tried FIRST; the literal gaps 0..maxGap are
--     always tried afterwards, so the observation changes order, not reach.
--
-- Every complete candidate is executed on every training input through the
-- same executor that predicts (Program.runConstructEnv); only  Render == O_j
-- for all j  makes it ConstructTrainExact.  Prefix rejections are counted
-- separately from executed programs.  The candidate streams are LAZY: only
-- what the scheduler pulls is generated, counted and charged (a per-family
-- prefix budget bounds the derivation work; the program budget bounds the
-- executions).  Two families are implemented (GroupPreserve+Pack,
-- SelectUnique+Place); MapEach+Construct, GroupPreserve+Transform and Compose
-- are reported as NotImplemented families, never as exhausted ones.
-- Scheduling between the implemented families is bounded (GroupFirst /
-- IndividualFirst / FairInterleave with a share cap) so that no family
-- starves.  The predicate partial order is used ONLY to propagate the sound
-- "empty selection on some case" fact along PROVEN edges.
module Synthesis.Collection.Construct.Search
  ( Schedule(..), ConstructConfig(..), constructOff, constructOn, ConstructStatus(..), statusTextF0, statusCodeF0
  , FamilyStats(..), SelectionRecord(..), Candidate(..), ConstructResult(..), searchConstruct, f0MetricNames, f0Metrics
  ) where

import Latent.Grid
import Synthesis.Collection.Geometry.View (ViewId(..))
import Synthesis.Collection.Geometry.Cover (pixelSetNormalize, boundsOfPixels, BoundsE(..), Rect(..))
import Synthesis.Collection.Output.MapConstruct (Component(..), ColourSpec(..))
import Synthesis.Collection.Construct.Types
import Synthesis.Collection.Construct.Scene
import Synthesis.Collection.Construct.Predicate
import Synthesis.Collection.Construct.Program
import Synthesis.Collection.Diagnostics (timedForce)
import Synthesis.Collection.Construct.F1Search (F1Config, f1Off)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Data.List (sortOn, nub, sort)
import Data.Maybe (isJust, isNothing, listToMaybe)

data Schedule = GroupFirst | IndividualFirst | FairInterleave deriving (Eq,Show)
data ConstructConfig = ConstructConfig
  { ccEnabled :: Bool
  , ccConstructOnly :: Bool          -- never enter the E5 / old paths
  , ccPreferConstruct :: Bool        -- Integrated: a train-exact construction is selected and the old paths are not entered
  , ccSchedule :: Schedule
  , ccRelationAxis :: Bool           -- UniqueDisjointProjectionAxis available (off: literal axes only)
  , ccSetObservation :: Bool         -- group appearance evidence orders selections and proposes observed constants first
  , ccSemanticDAG :: Bool            -- proven predicate edges propagate the empty-selection fact
  , ccProgramBudget :: Int           -- complete programs executed per task (each = up to n training renders)
  , ccPrefixBudget :: Int            -- prefix derivations (sound rejections) consumed per family before the family is cut
  , ccMaxGap :: Int                  -- literal gaps 0..ccMaxGap
  , ccMaxConjunctions :: Int         -- And(p,q) predicates appended to the base universe (entries)
  , ccAlternatives :: Int            -- train-exact programs recorded at most (cap)
  , ccAlternativeWindow :: Int       -- complete programs still executed after the first fit (alternatives are collected inside this window only)
  , ccPrioritySlice :: Int           -- percent of the budget the priority family may spend before the other family gets its turn
  , ccF1 :: F1Config                 -- Stage F1 typed Scene search (runs after the F0 families fail; f1Off = F0 unchanged)
  } deriving (Eq,Show)
constructOff, constructOn :: ConstructConfig
constructOff=ConstructConfig False False False GroupFirst True True True 2000 20000 3 24 64 300 75 f1Off
constructOn=constructOff {ccEnabled=True,ccPreferConstruct=True}

data ConstructStatus = ConstructTrainExact | NoFitInBoundedGrammar | BudgetTruncated | NoLegalView | NotAttempted deriving (Eq,Show)
statusTextF0 :: ConstructStatus -> String
statusTextF0=show
statusCodeF0 :: ConstructStatus -> Int
statusCodeF0 s=case s of ConstructTrainExact->1; NoFitInBoundedGrammar->2; BudgetTruncated->3; NoLegalView->4; NotAttempted->0

data FamilyStats = FamilyStats
  { fsFamily :: String, fsImplemented :: Bool
  , fsGenerated :: Int               -- complete programs pulled by the scheduler (lazy streams: equal to the executed ones)
  , fsEvaluated :: Int               -- complete programs executed on the training inputs
  , fsPrefixRejected :: Int          -- sound prefix rejections consumed
  , fsFits :: Int
  , fsFirstFit :: Maybe Int          -- family-local index among executed programs
  , fsFirstFitGlobal :: Maybe Int    -- global index among executed programs
  , fsTruncated :: Bool              -- the family still had candidates when the program or prefix budget cut it (no fit found)
  , fsRejections :: M.Map String Int, fsDagPruned :: Int } deriving (Eq,Show)

data SelectionRecord = SelectionRecord
  { srView :: ViewId, srPred :: Pred, srCounts :: [Int], srBags :: [BagSummary], srGroupObserved :: Bool, srNonEmpty :: Bool
  , srUnique :: [(UniqueSel,Bool)], srDagPruned :: Maybe String } deriving (Eq,Show)

data Candidate = Candidate { caFamily :: String, caProgram :: ConstructProgram, caCost :: Int, caEvidence :: [String] } deriving (Eq,Show)

data ConstructResult = ConstructResult
  { crStatus :: ConstructStatus, crReason :: String, crProgram :: Maybe ConstructProgram, crFits :: [(Int,Candidate)]
  , crFamilies :: [FamilyStats], crEvaluated :: Int, crGenerated :: Int, crPrefixRejected :: Int, crRenders :: Int, crSelectionEvals :: Int
  , crTruncated :: Bool, crFirstFitIndex :: Maybe Int, crFirstFitFamily :: Maybe String
  , crViews :: [ViewId], crSelections :: [SelectionRecord], crObservedMatches :: Int, crExecutableSelectors :: Int
  , crEdges :: [RefinementEdge], crDagPruned :: Int, crVisitOrder :: [(Int,String,String)]   -- (global executed index, family, text) first 64
  , crRejectSamples :: [(String,String,String)], crConfig :: ConstructConfig, crCases :: Int } deriving (Eq,Show)

familyPack, familyPlace :: String
familyPack="GroupPreserve+Pack"
familyPlace="SelectUnique+Place"
notImplementedFamilies :: [String]
notImplementedFamilies=["GroupPreserve+Transform","MapEach+Construct","Compose/MultiSource"]
emptyStats :: String -> Bool -> FamilyStats
emptyStats f impl=FamilyStats f impl 0 0 0 0 Nothing Nothing False M.empty 0

-- ---------------------------------------------------------------- items and scheduling

data Item = Eval Candidate | Reject String String   -- family, "<Kind>[/<SubKind>]: detail" (a sound prefix rejection: no program with this prefix can be train-exact)

data Acc = Acc { acEvaluated :: Int, acRenders :: Int, acFits :: [(Int,Candidate)], acStats :: M.Map String FamilyStats, acVisits :: [(Int,String,String)], acRejects :: [(String,String,String)] }

-- ---------------------------------------------------------------- the search

searchConstruct :: ConstructConfig -> [(Grid,Grid)] -> ConstructResult
searchConstruct cfg pairs
  | not (ccEnabled cfg) || null pairs = empty NotAttempted "construct search disabled" []
  | null views = empty NoLegalView "no background view is applicable on every training input" []
  | otherwise =
      let acc0=Acc 0 0 [] (M.fromList [(f,emptyStats f True) | f<-[familyPack,familyPlace]]) [] []
          -- the timer forces the consumption loop and its statistics (lazy generation happens inside the loop)
          (final,packRest,placeRest)=timedForce "f0_search" (\(a,_,_)->acEvaluated a+length (show (acStats a))+length (acFits a)+length (show (acRejects a))) (consume cfg pairs envs acc0 packItems placeItems)
          fits=reverse (acFits final)
          statOf f=acStats final M.! f
          -- a family is cut when candidates remain and no fit exists: by the program budget or by its prefix budget (forces at most one more stream element)
          famTrunc f rest=null fits && not (null rest) && (acEvaluated final>=ccProgramBudget cfg || fsPrefixRejected (statOf f)>=ccPrefixBudget cfg)
          stats=[(statOf familyPack) {fsGenerated=fsEvaluated (statOf familyPack),fsDagPruned=dagPrunedCount,fsTruncated=famTrunc familyPack packRest}
                ,(statOf familyPlace) {fsGenerated=fsEvaluated (statOf familyPlace),fsTruncated=famTrunc familyPlace placeRest}]
                ++[emptyStats f False | f<-notImplementedFamilies]
          truncated=any fsTruncated stats
          totalRejects=sum (map fsPrefixRejected stats)
          status | not (null fits) = ConstructTrainExact
                 | truncated = BudgetTruncated
                 | otherwise = NoFitInBoundedGrammar
          reason=case fits of
            ((i,c):_)->"complete "++caFamily c++" program #"++show i++" of "++show (acEvaluated final)++" executed renders every training output: "++programText (caProgram c)
            []->if truncated then "budget cut before a fit (executed "++show (acEvaluated final)++"/"++show (ccProgramBudget cfg)++" programs, "++show totalRejects++" prefixes rejected, per-family prefix budget "++show (ccPrefixBudget cfg)++"; candidates remained)"
                else "none of the "++show (acEvaluated final)++" executed complete programs of the two implemented families renders every training output ("++show totalRejects++" prefixes rejected by sound derivation; MapEach/Transform/Compose families NotImplemented)"
      in ConstructResult status reason (fmap (caProgram . snd) (listToMaybe fits)) fits stats (acEvaluated final) (sum (map fsGenerated stats)) totalRejects (acRenders final) (length selections)
           truncated (fmap fst (listToMaybe fits)) (fmap (caFamily . snd) (listToMaybe fits)) views selections (length [s | s<-selections, srGroupObserved s]) (length [s | s<-selections, srNonEmpty s])
           edges dagPrunedCount (reverse (acVisits final)) (reverse (acRejects final)) cfg (length pairs)
  where
    empty st why vs=ConstructResult st why Nothing [] ([emptyStats f True | f<-[familyPack,familyPlace]]++[emptyStats f False | f<-notImplementedFamilies]) 0 0 0 0 0 False Nothing Nothing vs [] 0 0 [] 0 [] [] cfg (length pairs)
    inputs=map fst pairs; outputs=map snd pairs
    envs=map (envFor Nothing) inputs
    views=legalViewsFor inputs
    outBags=map outputBags outputs
    inColours=foldr1 (\a b->[c | c<-a, c `elem` b]) [nub (concat (rows g)) | g<-inputs]
    outColours=sort (foldr1 (\a b->[c | c<-a, c `elem` b]) [nub (concat (rows g)) | g<-outputs])
    atoms=basePredicates (sort inColours)
    conjunctions=take (ccMaxConjunctions cfg) [PAnd a b | (i,a)<-zip [0::Int ..] atoms, (j,b)<-zip [0..] atoms, i<j, a/=PAll, b/=PAll, compatible a b]
    compatible a b=case (a,b) of
      (ColourIs _,ColourIs _)->False; (ColourIsNot _,ColourIsNot _)->False
      (IsHollow,IsHollowRectangle)->False; (IsHollowRectangle,IsHollow)->False
      (IsSolidRectangle,IsHollow)->False; (IsSolidRectangle,IsHollowRectangle)->False
      (TouchesCanvasBorder,NotTouchesCanvasBorder)->False
      _->True
    preds=sortOn predCost (atoms++conjunctions)
    edges=if ccSemanticDAG cfg then refinementEdges preds else []
    -- selections: evaluated once per (view, predicate), general predicates first so that proven edges can propagate emptiness
    selections=buildSelections
    buildSelections=go [] M.empty [(v,p) | p<-preds, v<-views]
      where
        go acc _ []=reverse acc
        go acc emptyOn ((v,p):rest)=
          let pruneBy=[ (q,reProof e) | e<-edges, reSpecific e==p, let q=reGeneral e, M.findWithDefault False (v,q) emptyOn ]
          in case pruneBy of
               ((q,why):_)->go (SelectionRecord v p [] [] False False [] (Just ("empty on some case because "++predText q++" is empty there; proven edge: "++why)):acc) (M.insert (v,p) True emptyOn) rest
               []->
                 let per=[either (const []) snd (evalSet env (FilterSet p (ExtractObjects v))) | env<-envs]
                     bags=map bagOf per
                     nonEmpty=all (not . null) per
                     observed=nonEmpty && and [any (\ob->obBag ob==b) obs | (b,obs)<-zip bags outBags]
                     uniq=[(sel,all (\os->isJust (uniqueOf sel os)) per) | sel<-[TheOnly,LargestArea,SmallestArea]]
                     rec=SelectionRecord v p (map length per) (map bagSummary bags) observed nonEmpty uniq Nothing
                 in go (rec:acc) (M.insert (v,p) (not nonEmpty) emptyOn) rest
    dagPrunedCount=length [() | s<-selections, isJust (srDagPruned s)]
    uniqueOf sel os=case sel of
      TheOnly->case os of [o]->Just o; _->Nothing
      LargestArea->ext (negate . objArea) os
      SmallestArea->ext objArea os
    ext f os=case sortOn f os of (a:b:_) | f a==f b->Nothing; (a:_)->Just a; []->Nothing
    selectionOrder=sortOn (\s->(not (ccSetObservation cfg && srGroupObserved s),predCost (srPred s),viewIndex (srView s))) [s | s<-selections, isNothing (srDagPruned s)]
    viewIndex v=length (takeWhile (/=v) views)
    -- unique references available on every case (bounded, cheapest first): anchors of cross-object relations
    refCands=take 16 (sortOn refCostOf [SelectUnique sel (FilterSet p (ExtractObjects v)) | s<-sortOn (\s->(predCost (srPred s),viewIndex (srView s))) selections, isNothing (srDagPruned s), let p=srPred s, let v=srView s, length (predAtoms p)==1, (sel,True)<-srUnique s])
    refCostOf (SelectUnique _ s)=setCostOf s
    setCostOf (ExtractObjects _)=1
    setCostOf (FilterSet q s)=predCost q+setCostOf s
    sourceOf s=case srPred s of PAll->ExtractObjects (srView s); p->FilterSet p (ExtractObjects (srView s))
    perCaseObjs s=[either (const []) snd (evalSet env (sourceOf s)) | env<-envs]
    -- the structured sub-kind of an error ("AmbiguousAxis", "NoDisjointAxis", "AmbiguousOrder", ...): the message text up to the first colon
    subKind e=takeWhile (/=':') (drop (length (errorKind e)+2) (errorText e))
    -- ---- Pack family (lazy)
    packItems=concat [packFor s | s<-selectionOrder, srNonEmpty s]
    packFor s=
      let src=sourceOf s
          objs=perCaseObjs s
          axes=[UniqueDisjointProjectionAxis | ccRelationAxis cfg]++[Horizontal,Vertical]
      in concat [axisBranch s src objs ax | ax<-axes]
    axisBranch s src objs axE=
      let resolved=[resolveAxis axE os | os<-objs]
      in case [e | Left e<-resolved] of
           (e:_)->[Reject familyPack (errorKind e++"/"++subKind e++": axis "++show axE++" ("++errorText e++")")]
           []->
             let axes=[ax | Right (ax,_)<-resolved]
                 ordered=[orderObjects ax SortByMin os | (ax,os)<-zip axes objs]
             in case [e | Left e<-ordered] of
                  (e:_)->[Reject familyPack (errorKind e++"/"++subKind e++": order along "++show axE++" ("++errorText e++")")]
                  []->
                    let ords=[o | Right o<-ordered]
                        observed=if ccSetObservation cfg && srGroupObserved s then observedLayout axes ords else Nothing
                        gaps=maybe [] (\(g,_)->[g]) observed++[g | g<-[0..ccMaxGap cfg], Just g/=fmap fst observed]
                    in concat [gapBranch s src axE axes ords g (observed >>= snd) | g<-gaps]
    -- observed gap / anchor from an output decomposition whose bag equals the selection (evidence only)
    observedLayout axes ords=
      let perCase=[ obsOne j ax os | (j,(ax,os))<-zip [0::Int ..] (zip axes ords) ]
          obsOne j ax os=listToMaybe [ (g,(ax0,ay0)) | ob<-outBags!!j, obBag ob==bagOf os
                                   , let outs=sortOn (objMin ax) (obObjects ob)
                                   , map appearanceOf outs==map appearanceOf os
                                   , let perp=nub [objMin (otherAxis ax) o | o<-outs], length perp==1
                                   , let gs=nub [objMin ax b-objMax ax a-1 | (a,b)<-zip outs (drop 1 outs)], length gs<=1
                                   , let g=case gs of [x]->x; _->0, g>=0
                                   , (first:_)<-[outs], let ax0=objMin AX first, let ay0=objMin AY first ]
      in case sequence perCase of
           Just xs@(x:_) | length (nub (map fst xs))==1 -> Just (fst x, if length (nub (map snd xs))==1 then Just (snd x) else Nothing)
           _->Nothing
    gapBranch s src axE axes ords g obsAnchor=
      let extents=[ let origins=packOrigins ax g (0,0) os in extentOf [S.map (\(Coord x y)->Coord (x+ox) (y+oy)) (pixelSetNormalize (soPixels o)) | (o,(ox,oy))<-origins] | (ax,os)<-zip axes ords ]
          dims=[dimensions o | o<-outputs]
          -- TightBounds: anchor = dims - extent, identical and non-negative on every case
          tightAnchors=let ds=nub [ (gridWidth d-w,gridHeight d-h) | (d,(w,h))<-zip dims extents ] in case ds of [(ax0,ay0)] | ax0>=0 && ay0>=0->[AnchorLiteral ax0 ay0]; _->[]
          tightReject=[Reject familyPack ("TightBoundsDimsMismatch: output dims minus packed extent is not one non-negative anchor ("++show (nub [(gridWidth d-w,gridHeight d-h) | (d,(w,h))<-zip dims extents])++")") | null tightAnchors]
          asInputOk=and [dimensions i==dimensions o | (i,o)<-pairs]
          asInputAnchors=if not asInputOk then [] else maybe [] (\(ax0,ay0)->[AnchorLiteral ax0 ay0]) obsAnchor++[AnchorLiteral 0 0 | isNothing obsAnchor]++[AnchorFromObject r | r<-refCands]
          asInputReject=[Reject familyPack "CanvasDimsMismatch: CanvasAsInput needs output dims equal to input dims" | not asInputOk]
          mk cv an=let placedPx=[ placedPixels ax g an os j | (j,(ax,os))<-zip [0::Int ..] (zip axes ords) ]
                   in case sequence placedPx of
                        Nothing->[Reject familyPack ("AnchorUnresolved: anchor "++show an++" cannot be resolved on every case")]
                        Just pxs->let (bgs,rj)=backgroundsFor familyPack (setView src) pxs in [Eval (Candidate familyPack (mkConstructProgram prov (Pack src axE SortByMin (GapLiteral g) an AlignMin cv bg)) 0 ev) | bg<-bgs]++rj
          prov="F0 "++familyPack++"; "++show (ccSchedule cfg)++"; input only"
          ev=["GroupObserved" | srGroupObserved s]++["ObservedGap" | isJust obsAnchor]
      in tightReject++concat [mk TightBounds an | an<-tightAnchors]++asInputReject++concat [mk CanvasAsInput an | an<-asInputAnchors]
    placedPixels ax g an os j=do
      anchor<-case an of
        AnchorLiteral x y->Just (x,y)
        AnchorFromObject r->either (const Nothing) (\(_,o)->Just (objMin AX o,objMin AY o)) (evalRef (envs!!j) r)
        AnchorKeepSource->Nothing
      Just (S.unions [S.map (\(Coord x y)->Coord (x+ox) (y+oy)) (pixelSetNormalize (soPixels o)) | (o,(ox,oy))<-packOrigins ax g anchor os])
    extentOf pxs=let px=S.unions pxs in if S.null px then (0,0) else (maximum [x | Coord x _<-S.toList px]+1,maximum [y | Coord _ y<-S.toList px]+1)
    -- background candidates from the residual of every output outside the placed pixels (sound: the residual must be one colour);
    -- BgFromView refers to the background of the program's SOURCE view (the same scene the executor reads)
    backgroundsFor fam view pxs=
      let residual=[ nub (M.elems (M.withoutKeys om px)) | (om,px)<-zip outMaps pxs ]
          sceneBgs=[ either (const Nothing) isBackground (envScene env view) | env<-envs ]
      in if any ((>1) . length) residual then ([],[Reject fam ("ResidualNotUniform: output cells outside the placed pixels carry several colours "++show (filter ((>1) . length) residual))])
         else let cs=nub (concat residual)
                  lits=case cs of [c]->[BgLiteral c]; []->[BgLiteral 0]; _->[]
                  fromView=[BgFromView | and [ maybe True (\b->null r || r==[b]) sb | (r,sb)<-zip residual sceneBgs ], all isJust sceneBgs]
              in (fromView++lits,[Reject fam ("BackgroundInconsistent: residual colours differ across cases "++show cs) | null lits && null fromView])
    -- output cells as maps (built once per task; every prefix check is a map lookup)
    outMaps=[M.fromList [(Coord x y,c) | (y,row)<-zip [0..] (rows g), (x,c)<-zip [0..] row] | g<-outputs]
    -- ---- Place family (lazy)
    placeItems=concat [placeFor s sel | s<-selectionOrder, (sel,True)<-srUnique s]
    placeFor s sel=
      let ref=SelectUnique sel (sourceOf s)
          objs=[either (const Nothing) (Just . snd) (evalRef env ref) | env<-envs]
      in case sequence objs of
           Nothing->[Reject familyPlace ("SelectionError/NotUnique: "++refText ref++" is not unique on every case")]
           Just os->
             -- single components are computed once per (reference, case); a component list is the concatenation
             let single=M.fromList [(c,[placeComponents [c] o | o<-os]) | c<-allComponents]
                 partsFor comps=[fmap concat (sequence [single M.! c !! j | c<-comps]) | j<-[0..length os-1]]
             in concat [compBranch ref os comps (partsFor comps) | comps<-componentLists]
    colourSpecs=SourceColour:[ConstColour c | c<-outColours]
    allComponents=[KeepSource c | c<-colourSpecs]++[FillBBox k c | k<-[0,1], c<-colourSpecs]++[ShellAround k c | k<-[1,2], c<-colourSpecs]++[FillInterior c | c<-colourSpecs]
    componentLists=
      let keep=[c | c@KeepSource{}<-allComponents]; fills=[c | c@FillBBox{}<-allComponents]; shells=[c | c@ShellAround{}<-allComponents]; interiors=[c | c@FillInterior{}<-allComponents]
      in [[k] | k<-keep]++[[f] | f<-fills]++[[sh] | sh<-shells]++[[i] | i<-interiors]
         ++[[k,sh] | k<-keep, sh<-shells]++[[k,i] | k<-keep, i<-interiors]++[[sh,i] | sh<-shells, i<-interiors]++[[k,sh,i] | k<-keep, sh<-shells, i<-interiors]
    compBranch ref os comps parts=
      case [e | Left e<-parts] of
           (e:_)->[Reject familyPlace ("ComponentError: "++show comps++": "++errorText e)]
           []->
             let pxs=[S.unions [px | (_,_,px)<-p] | Right p<-parts]
                 mins=[case boundsOfPixels px of PixelBounds b->(rx0 b,ry0 b); EmptyBounds->(0,0) | px<-pxs]
                 extents=map (\px->extentOf [pixelSetNormalize px]) pxs
                 dims=[dimensions o | o<-outputs]
                 tightAnchors=let ds=nub [(gridWidth d-w,gridHeight d-h) | (d,(w,h))<-zip dims extents] in case ds of [(ax0,ay0)] | ax0>=0 && ay0>=0->[AnchorLiteral ax0 ay0]; _->[]
                 tightReject=[Reject familyPlace "TightBoundsDimsMismatch: output dims minus component extent is not one non-negative anchor" | null tightAnchors]
                 asInputOk=and [dimensions i==dimensions o | (i,o)<-pairs]
                 keepOk=asInputOk && and [ all (\(p,c)->M.lookup p om==Just c) (concat [[(p,colour) | p<-S.toList px] | (_,colour,px)<-parts']) | (Right parts',om)<-zip parts outMaps ]
                 asInputAnchors=if not asInputOk then [] else [AnchorKeepSource | keepOk]++[AnchorFromObject r | r<-refCands, r/=ref]
                 prov="F0 "++familyPlace++"; "++show (ccSchedule cfg)++"; input only"
                 ev=["UniqueSelector"]
                 translate (mx,my) (ax0,ay0) px=S.map (\(Coord x y)->Coord (x-mx+ax0) (y-my+ay0)) px
                 mk cv an=let placed=[ case an of
                                         AnchorLiteral x y->Just (translate m (x,y) px)
                                         AnchorKeepSource->Just px
                                         AnchorFromObject r->either (const Nothing) (\(_,o)->Just (translate m (objMin AX o,objMin AY o) px)) (evalRef (envs!!j) r)
                                     | (j,(m,px))<-zip [0::Int ..] (zip mins pxs) ]
                          in case sequence placed of
                               Nothing->[Reject familyPlace ("AnchorUnresolved: anchor "++show an++" cannot be resolved on every case")]
                               Just ps->let (bgs,rj)=backgroundsFor familyPlace (refView ref) ps in [Eval (Candidate familyPlace (mkConstructProgram prov (Place ref comps an cv bg)) 0 ev) | bg<-bgs]++rj
             in tightReject++concat [mk TightBounds an | an<-tightAnchors]++[Reject familyPlace "CanvasDimsMismatch: CanvasAsInput needs output dims equal to input dims" | not asInputOk]++concat [mk CanvasAsInput an | an<-asInputAnchors]

-- ---------------------------------------------------------------- consumer (pulls lazily; returns the untouched remainders)

consume :: ConstructConfig -> [(Grid,Grid)] -> [Env] -> Acc -> [Item] -> [Item] -> (Acc,[Item],[Item])
consume cfg pairs envs=go
  where
    budget=ccProgramBudget cfg
    slice=budget*ccPrioritySlice cfg `div` 100
    go acc packs places
      | length (acFits acc)>=ccAlternatives cfg = (acc,packs,places)
      | acEvaluated acc>=budget = (acc,packs,places)
      -- alternatives are collected inside a bounded window after the first fit, then the search stops
      | not (null (acFits acc)) && acEvaluated acc-fst (last (acFits acc))>ccAlternativeWindow cfg = (acc,packs,places)
      | otherwise = case pick acc packs places of
          Nothing->(acc,packs,places)
          Just (Reject fam why,packs',places')->go (reject acc fam why) packs' places'
          Just (Eval c,packs',places')->go (evaluate acc c) packs' places'
    evals f acc=fsEvaluated (acStats acc M.! f)
    prefixes f acc=fsPrefixRejected (acStats acc M.! f)
    -- a family offers its next item only while it has one and its prefix budget is not spent
    avail f acc items=not (null items) && prefixes f acc<ccPrefixBudget cfg
    pick acc packs places=
      let packOk=avail familyPack acc packs; placeOk=avail familyPlace acc places
          fromPack=case packs of (i:rest)->Just (i,rest,places); []->Nothing
          fromPlace=case places of (i:rest)->Just (i,packs,rest); []->Nothing
      in case ccSchedule cfg of
           GroupFirst | packOk && (evals familyPack acc<slice || not placeOk)->fromPack
                      | placeOk && (evals familyPlace acc<slice || not packOk)->fromPlace
                      | packOk->fromPack
                      | placeOk->fromPlace
                      | otherwise->Nothing
           IndividualFirst | placeOk && (evals familyPlace acc<slice || not packOk)->fromPlace
                           | packOk && (evals familyPack acc<slice || not placeOk)->fromPack
                           | placeOk->fromPlace
                           | packOk->fromPack
                           | otherwise->Nothing
           FairInterleave | packOk && placeOk->if evals familyPack acc<=evals familyPlace acc then fromPack else fromPlace
                          | packOk->fromPack
                          | placeOk->fromPlace
                          | otherwise->Nothing
    reject acc fam why=acc {acStats=M.adjust (\f->f {fsPrefixRejected=fsPrefixRejected f+1,fsRejections=M.insertWith (+) (prefixKind why) 1 (fsRejections f)}) fam (acStats acc), acRejects=keep32 (fam,"prefix",why) (acRejects acc)}
    -- the first 32 samples are kept (the early structural rejections are the informative ones)
    keep32 x xs=if length xs<32 then x:xs else xs
    prefixKind why=takeWhile (\ch->ch/=':' && ch/=' ') why
    evaluate acc c=
      let i=acEvaluated acc
          (outcome,renders)=runAll 0 (zip envs pairs)
          runAll n []=("fit",n)
          runAll n ((env,(_,y)):rest)=case runConstructEnv env (caProgram c) of
            Left e->(errorKind e,n+1)
            Right ex->if exGrid ex==y then runAll (n+1) rest else ("Mismatch",n+1)
          fam=caFamily c
          stats=acStats acc M.! fam
          stats'=if outcome=="fit" then stats {fsEvaluated=fsEvaluated stats+1,fsFits=fsFits stats+1,fsFirstFit=maybe (Just (fsEvaluated stats)) Just (fsFirstFit stats),fsFirstFitGlobal=maybe (Just i) Just (fsFirstFitGlobal stats)}
                  else stats {fsEvaluated=fsEvaluated stats+1,fsRejections=M.insertWith (+) outcome 1 (fsRejections stats)}
      in acc {acEvaluated=i+1,acRenders=acRenders acc+renders,acFits=if outcome=="fit" then (i,c {caCost=programCost (caProgram c)}):acFits acc else acFits acc
             ,acStats=M.insert fam stats' (acStats acc),acVisits=if length (acVisits acc)<64 then (i,fam,programText (caProgram c)):acVisits acc else acVisits acc
             ,acRejects=if outcome=="fit" then acRejects acc else keep32 (fam,programText (caProgram c),outcome) (acRejects acc)}

-- ---------------------------------------------------------------- metrics

f0MetricNames :: [String]
f0MetricNames=words "f0_attempted f0_status_code f0_train_exact f0_generated f0_evaluated f0_prefix_rejected f0_renders f0_selection_evals f0_pack_generated f0_pack_evaluated f0_pack_fits f0_pack_prefix_rejected f0_place_generated f0_place_evaluated f0_place_fits f0_place_prefix_rejected f0_first_fit_index f0_first_fit_family f0_observed_matches f0_executable_selectors f0_dag_edges f0_dag_pruned f0_budget_truncated f0_alternatives f0_program_kind f0_selected_after_old_failure f0_old_paths_skipped"
f0Metrics :: ConstructResult -> [(String,Int)]
f0Metrics r=
  let fam f=head ([x | x<-crFamilies r, fsFamily x==f]++[emptyStats f False])
  in [("f0_attempted",1),("f0_status_code",statusCodeF0 (crStatus r)),("f0_train_exact",if crStatus r==ConstructTrainExact then 1 else 0)
     ,("f0_generated",crGenerated r),("f0_evaluated",crEvaluated r),("f0_prefix_rejected",crPrefixRejected r),("f0_renders",crRenders r),("f0_selection_evals",crSelectionEvals r)
     ,("f0_pack_generated",fsGenerated (fam familyPack)),("f0_pack_evaluated",fsEvaluated (fam familyPack)),("f0_pack_fits",fsFits (fam familyPack)),("f0_pack_prefix_rejected",fsPrefixRejected (fam familyPack))
     ,("f0_place_generated",fsGenerated (fam familyPlace)),("f0_place_evaluated",fsEvaluated (fam familyPlace)),("f0_place_fits",fsFits (fam familyPlace)),("f0_place_prefix_rejected",fsPrefixRejected (fam familyPlace))
     ,("f0_first_fit_index",maybe (-1) id (crFirstFitIndex r)),("f0_first_fit_family",case crFirstFitFamily r of Just f | f==familyPack->1; Just _->2; Nothing->0)
     ,("f0_observed_matches",crObservedMatches r),("f0_executable_selectors",crExecutableSelectors r),("f0_dag_edges",length (crEdges r)),("f0_dag_pruned",crDagPruned r)
     ,("f0_budget_truncated",if crTruncated r then 1 else 0),("f0_alternatives",length (crFits r))
     ,("f0_program_kind",case crProgram r of Nothing->0; Just p->if programKind p=="constructive_group_pack" then 1 else 2)]
