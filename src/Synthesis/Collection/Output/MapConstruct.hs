-- LATIS Stage E5-B: one-layer Map / Filter constructions over the INPUT objects.
--
--   Output = Canvas(canvas, background) U Map(lambda, Filter(pred, InputObjects view))
--   lambda = a fixed list of per-object components, each producing one placed
--   object with a literal shape:
--     KeepSource c      the object's own pixels
--     FillBBox k c      the object's bounding box expanded by k (a solid rectangle)
--     ShellAround k c   the ring of thickness k around the bounding box
--     FillInterior c    the bounding-box pixels the object does not cover
--   colours are the source object's colour or a frozen constant.
--
-- Every candidate is rendered through the E4 SceneT renderer (renderScene) with
-- a fully literal scene: overlapping components (within or across objects) and
-- pixels outside the canvas are RenderInvalid, never silently painted.  The
-- rendering is a set operation on disjoint pixel sets, so it does not depend
-- on the order of the source objects (checked explicitly in the witness).
-- Not covered (reported as such, not approximated): variable arity other than
-- "one component list per source object", relations between distinct objects,
-- non-linear repeats, multi-colour sources, recolouring by rank.
module Synthesis.Collection.Output.MapConstruct
  ( SourceSet(..), ColourSpec(..), Component(..), MapCanvas(..), MapBg(..), MapProgram(..), MapWitness(..), MapFit(..)
  , runMapProgram, mapSceneFor, fitMap, fitMapWith, sourceAvailable, mapProgramText, mapProgramJSON, mapFitJSON, mapCost, mapVersion, maskToShape
  , mandatoryConflict, sourceObjects, componentObject, candidates, candidatesWith
  ) where

import Latent.Grid
import Synthesis.Collection.Geometry.View (ViewId(..), viewText)
import Synthesis.Collection.Geometry.Cover (PixelSet)
import Synthesis.Collection.Output.Template
import Synthesis.Collection.Output.InputCtx
import Synthesis.Collection.Diagnostics (jstr, jobj, jarr, jbool, jmaybe, timedForce)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Data.List (sortOn, nub, sort)
import Data.Maybe (isJust)
import Synthesis.Collection.Region.ShapeMDL (evalShape)

mapVersion :: String
mapVersion="E5-map-v1: Map(components, Filter(pred, InputObjects view)) with KeepSource|FillBBox k|ShellAround k|FillInterior, colour Source|Const; canvas AsInput|Fixed; background AsInput|Fixed; rendered by E4 renderScene (disjoint objects, inside canvas)"

data SourceSet = AllObjects ViewId | ColourIs ViewId Int | ColourNot ViewId Int | AreaAtLeast ViewId Int deriving (Eq,Ord,Show)
data ColourSpec = SourceColour | ConstColour Int deriving (Eq,Ord,Show)
data Component = KeepSource ColourSpec | FillBBox Int ColourSpec | ShellAround Int ColourSpec | FillInterior ColourSpec deriving (Eq,Ord,Show)
data MapCanvas = CanvasAsInput | CanvasFixed Int Int deriving (Eq,Ord,Show)
data MapBg = BgAsInput | BgFixed Int deriving (Eq,Ord,Show)
data MapProgram = MapProgram { mpSource :: SourceSet, mpComponents :: [Component], mpCanvas :: MapCanvas, mpBg :: MapBg } deriving (Eq,Ord,Show)

sourceView :: SourceSet -> ViewId
sourceView s=case s of AllObjects v->v; ColourIs v _->v; ColourNot v _->v; AreaAtLeast v _->v
sourceObjects :: InputCtx -> SourceSet -> Either String [ObjInfo]
sourceObjects ctx s=do
  vi<-viewInfo ctx (sourceView s)
  let os=viObjects vi
  Right (case s of AllObjects _->os; ColourIs _ c->[o | o<-os, oiColour o==c]; ColourNot _ c->[o | o<-os, oiColour o/=c]; AreaAtLeast _ n->[o | o<-os, oiArea o>=n])

-- A pixel set as a literal ShapeT in its own local frame (disjoint row runs
-- joined by DisjointUnion) together with its canvas anchor; Nothing when empty.
maskToShape :: PixelSet -> Maybe (ShapeT,Int,Int)
maskToShape px
  | S.null px = Nothing
  | otherwise =
      let xs=[x | Coord x _<-S.toList px]; ys=[y | Coord _ y<-S.toList px]
          x0=minimum xs; y0=minimum ys
          runsOf y=let row=sort [x | Coord x y'<-S.toList px, y'==y] in go row
            where go []=[]; go (a:rest)=let (r,more)=span' a rest in (a,r):go more
                  span' a (b:rest) | b==a+1=span' b rest
                  span' a rest=(a,rest)
          rects=[TRect (ILit (a-x0)) (ILit (y-y0)) (ILit (b-x0)) (ILit (y-y0)) | y<-nub (sort ys), (a,b)<-runsOf y]
      in Just (foldr1 TUnion rects,x0,y0)

componentObject :: Component -> ObjInfo -> Either String (Maybe ObjectT)
componentObject comp o=
  let colourOf c=CLit (case c of SourceColour->oiColour o; ConstColour k->k)
      bboxPixels k=S.fromList [Coord x y | x<-[oiX o-k..oiX o+oiW o-1+k], y<-[oiY o-k..oiY o+oiH o-1+k]]
  in case comp of
       KeepSource c->Right (fmap (\(sh,x,y)->TPlace sh (colourOf c) (ILit x) (ILit y)) (maskToShape (oiMask o)))
       FillBBox k c->Right (Just (TPlace (TRect (ILit 0) (ILit 0) (ILit (oiW o-1+2*k)) (ILit (oiH o-1+2*k))) (colourOf c) (ILit (oiX o-k)) (ILit (oiY o-k))))
       ShellAround k c
         | k<1->Left "ShellAround needs thickness >= 1"
         | otherwise->Right (Just (TPlace (TDiff (TRect (ILit 0) (ILit 0) (ILit (oiW o-1+2*k)) (ILit (oiH o-1+2*k))) (TRect (ILit k) (ILit k) (ILit (k+oiW o-1)) (ILit (k+oiH o-1)))) (colourOf c) (ILit (oiX o-k)) (ILit (oiY o-k))))
       FillInterior c->Right (fmap (\(sh,x,y)->TPlace sh (colourOf c) (ILit x) (ILit y)) (maskToShape (S.difference (bboxPixels 0) (oiMask o))))

-- The literal scene a map program denotes on one input (objects in reading order).
mapSceneFor :: MapProgram -> InputCtx -> Either String (SceneT,[(Int,[Int])])
mapSceneFor mp ctx=do
  os<-sourceObjects ctx (mpSource mp)
  vi<-viewInfo ctx (sourceView (mpSource mp))
  let (w,h)=case mpCanvas mp of CanvasAsInput->(icW ctx,icH ctx); CanvasFixed a b->(a,b)
  bg<-case mpBg mp of
    BgFixed c->Right c
    BgAsInput->case sourceView (mpSource mp) of
      LegacyView->Right 0
      v->maybe (Left ("view "++viewText v++" has no background colour on this input")) Right (viBackground vi)
  perObject<-sequence [sequence [componentObject c o | c<-mpComponents mp] | o<-os]
  let placed=[TSingle ob | obs<-perObject, Just ob<-obs]
      counts=[(i,[maybe 0 (const 1) m | m<-obs]) | (i,obs)<-zip [0..] perObject]
  Right (TCanvas (ILit w) (ILit h) (BgLit bg) placed,counts)

-- ONE input grid.
runMapProgram :: MapProgram -> Grid -> Either String Grid
runMapProgram mp g=do
  (sc,_)<-mapSceneFor mp (inputCtx g)
  rdGrid <$> renderScene sc M.empty

-- Cost (frozen): source 1 (+1 filter, +1 parameter), component 2 (+1 thickness, +1 constant colour), canvas 1 (fixed 2), background 1 (fixed 2).
mapCost :: MapProgram -> Int
mapCost mp=srcC (mpSource mp)+sum (map compC (mpComponents mp))+(case mpCanvas mp of CanvasAsInput->1; _->2)+(case mpBg mp of BgAsInput->1; _->2)
  where srcC s=case s of AllObjects _->1; _->3
        compC c=2+(case c of FillBBox k _->if k==0 then 0 else 1; ShellAround _ _->1; _->0)+(case colourOf c of SourceColour->0; _->1)
        colourOf c=case c of KeepSource x->x; FillBBox _ x->x; ShellAround _ x->x; FillInterior x->x

data MapWitness = MapWitness { mwCase :: Int, mwSourceCount :: Int, mwComponentPixels :: [(Int,[Int])], mwExact :: Bool, mwOrderInvariant :: Bool, mwRender :: String } deriving (Eq,Show)
data MapFit = MapFit { mfStatus :: String, mfReason :: String, mfProgram :: Maybe MapProgram, mfWitness :: [MapWitness], mfCandidates :: Int, mfRendered :: Int, mfFirstFitIndex :: Maybe Int
                     , mfFailures :: [(String,Int)], mfTruncated :: Bool, mfSourceAvailable :: Bool, mfAlternatives :: [MapProgram], mfPrechecked :: Int
                     , mfSafeChecked :: Int, mfSafeRejected :: Int, mfCacheHits :: Int, mfPruneWitnesses :: [(MapProgram,String)], mfBudgetUsed :: Int } deriving (Eq,Show)

-- Necessary condition after Filter: every emitted cell is mandatory and the
-- renderer permits neither erase nor overwrite. Missing pixels are NOT tested.
-- Canvas is fixed to the training output dimensions by the candidate grammar.
mandatoryConflict :: [(Grid,Grid)] -> [InputCtx] -> MapProgram -> Maybe String
mandatoryConflict pairs ctxs mp=first [checkCase k y ctx | (k,((_,y),ctx))<-zip [0::Int ..] (zip pairs ctxs)]
  where
    first []=Nothing; first (Nothing:xs)=first xs; first (x:_)=x
    checkCase k y ctx=case sourceObjects ctx (mpSource mp) of
      Left e->Just ("SourceUnavailable: "++e)
      Right os->go k y M.empty [(i,c,o) | (i,o)<-zip [0::Int ..] os,c<-mpComponents mp]
    go _ _ _ []=Nothing
    go k y seen ((i,c,o):rest)=case componentObject c o of
      Left e->Just ("InvalidComponent: "++e)
      Right Nothing->go k y seen rest
      Right (Just ob)->case shapeOfTemplate M.empty (otShape ob) >>= evalShape of
        Left e->Just ("InvalidShape: "++e)
        Right px->
          let ox=either (const 0) id (evalInt M.empty (otX ob)); oy=either (const 0) id (evalInt M.empty (otY ob)); col=either (const (-1)) id (evalColour M.empty (otColour ob))
              cells=[Coord (x+ox) (z+oy) | Coord x z<-S.toList px]; Dimensions w h=dimensions y
              bad=[(p,why) | p@(Coord x z)<-cells,why<-
                ["InvalidOutOfCanvas" | x<0 || z<0 || x>=w || z>=h]++
                ["GuaranteedOverlap" | M.member p seen]++
                ["GuaranteedColourMismatch" | x>=0,z>=0,x<w,z<h,rows y!!z!!x/=col]]
          in case bad of
            ((p,why):_)->Just (why++" case="++show k++" pixel="++show p++" object="++show i++" component="++show c++" emitted="++show col)
            []->go k y (foldr (\p->M.insert p i) seen cells) rest

-- Is there a view on which every training input has at least one object?
sourceAvailable :: [InputCtx] -> Bool
sourceAvailable ctxs=not (null ctxs) && or [all (\c->either (const False) (not . null . viObjects) (viewInfo c v)) ctxs | v<-legalViewsOf ctxs]

candidates :: [(Grid,Grid)] -> [InputCtx] -> ([MapProgram],Int)
candidates=candidatesWith True
candidatesWith :: Bool -> [(Grid,Grid)] -> [InputCtx] -> ([MapProgram],Int)
candidatesWith legacyPrecheck pairs ctxs=
  let views=legalViewsOf ctxs
      inColours=commonColoursOf ctxs
      outColours=sort (nub (concatMap (concat . rows . snd) pairs))
      areas=sort (nub [a | c<-ctxs, v<-views, Right vi<-[viewInfo c v], o<-viObjects vi, let a=oiArea o, a<=9])
      sources=[AllObjects v | v<-views]++[ColourIs v c | v<-views, c<-inColours]++[ColourNot v c | v<-views, c<-inColours]++[AreaAtLeast v n | v<-views, n<-areas, n>1]
      colours=SourceColour:[ConstColour c | c<-outColours]
      allComps=[KeepSource c | c<-colours]++[FillBBox k c | k<-[0,1], c<-colours]++[ShellAround k c | k<-[1,2], c<-colours]++[FillInterior c | c<-colours]
      -- component precheck (fitting time, training pairs): every pixel the component paints for every source
      -- object of every case must carry the component's colour in that training output and lie inside it
      consistent s comp=and [ok | ((_,y),c)<-zip pairs ctxs, let Dimensions w h=dimensions y, ok<-case sourceObjects c s of
                                   Left _->[False]
                                   Right os->[ all (\(Coord px py,col)->px>=0 && py>=0 && px<w && py<h && cellOf y px py==col) (compPixels comp o) | o<-os ]]
      compPixels comp o=case componentObject comp o of
        Right (Just ob)->
          let ox=either (const 0) id (evalInt M.empty (otX ob)); oy=either (const 0) id (evalInt M.empty (otY ob)); colr=either (const (-1)) id (evalColour M.empty (otColour ob))
          in either (const []) (\sh->[(Coord (x+ox) (y+oy),colr) | Coord x y<-S.toList sh]) (shapeOfTemplate M.empty (otShape ob) >>= evalShape)
        _->[]
      cellOf y px py=rows y!!py!!px
      compsFor s=let ok=[c | c<-allComps, not legacyPrecheck || consistent s c]
                     keep=[c | c@KeepSource{}<-ok]; fills=[c | c@FillBBox{}<-ok]; shells=[c | c@ShellAround{}<-ok]; interiors=[c | c@FillInterior{}<-ok]
                 in ([[k] | k<-keep]++[[f] | f<-fills]++[[sh] | sh<-shells]++[[i] | i<-interiors]
                     ++[[k,sh] | k<-keep, sh<-shells]++[[k,i] | k<-keep, i<-interiors]++[[sh,i] | sh<-shells, i<-interiors]
                     ++[[k,sh,i] | k<-keep, sh<-shells, i<-interiors],length allComps-length ok)
      perSource=[(s,compsFor s) | s<-sources]
      pre=sum [n | (_,(_,n))<-perSource]
      sameOut=case nub [dimensions y | (_,y)<-pairs] of [Dimensions w h]->[CanvasFixed w h]; _->[]
      sameAsIn=all (\(x,y)->dimensions x==dimensions y) pairs
      canvases=[CanvasAsInput | sameAsIn]++sameOut
      bgViewOk v=v==LegacyView || all (\c->either (const False) (isJust . viBackground) (viewInfo c v)) ctxs
      bgs s=[BgAsInput | bgViewOk (sourceView s)]++[BgFixed c | c<-outColours]
  in (sortOn mapCost [MapProgram s cs cv bg | cv<-canvases, (s,(comps,_))<-perSource, bg<-bgs s, cs<-comps],pre)

-- Enumerate in cost order and render every candidate on every training input
-- (stopping at the first failing case); the first train-exact program wins.
fitMap :: Int -> Int -> [(Grid,Grid)] -> MapFit
fitMap=fitMapWith False

fitMapWith :: Bool -> Int -> Int -> [(Grid,Grid)] -> MapFit
fitMapWith safe budget nAlt pairs=
  let ctxs=map (inputCtx . fst) pairs
      (cands,pre)=candidates pairs ctxs
      avail=sourceAvailable ctxs
      classify mp=go pairs ctxs 0
        where go [] _ n=("exact",n)
              go ((_,y):rest) (c:cs) n=case mapSceneFor mp c of
                Left e->(if "no background" `isIn` e then "BackgroundUnavailable" else "SourceUnavailable",n)
                Right (sc,_)->case timedForce "e51_map_render" (either length (length . rows . rdGrid)) (renderScene sc M.empty) of
                  Left e->(if "overlaps" `isIn` e then "RenderInvalid(overlap)" else if "outside" `isIn` e then "RenderInvalid(canvas)" else "RenderInvalid",n+1)
                  Right r->if rdGrid r==y then go rest cs (n+1) else ("RenderedNoFit",n+1)
              go _ [] n=("exact",n)
      isIn needle hay=any (\i->take (length needle) (drop i hay)==needle) [0..length hay-length needle]
      scan i [] fits fails rendered _ checked rejected hits proofs=(fits,fails,rendered,False,checked,rejected,hits,proofs,i)
      scan i (mp:rest) fits fails rendered cache checked rejected hits proofs
        | i>=budget = (fits,fails,rendered,True,checked,rejected,hits,proofs,i)
        | otherwise =
            let key=(mpSource mp,mpComponents mp)
                cached=M.lookup key cache
                proof=if safe then maybe (timedForce "e51_map_precheck" (maybe 0 length) (mandatoryConflict pairs ctxs mp)) id cached else Nothing
                cache'=if safe then M.insert key proof cache else cache
                checked'=checked+if safe then 1 else 0
                hits'=hits+if safe && isJust cached then 1 else 0
            in case proof of
              Just why->scan (i+1) rest fits (M.insertWith (+) "SafeNecessaryCondition" 1 fails) rendered cache' checked' (rejected+1) hits' (if length proofs<16 then proofs++[(mp,why)] else proofs)
              Nothing->let (st,r)=classify mp in
                if st=="exact" then (if length fits>=nAlt then (fits++[(i,mp)],fails,rendered+r,False,checked',rejected,hits',proofs,i+1) else scan (i+1) rest (fits++[(i,mp)]) fails (rendered+r) cache' checked' rejected hits' proofs)
                else scan (i+1) rest fits (M.insertWith (+) st 1 fails) (rendered+r) cache' checked' rejected hits' proofs
      (fits,fails,rendered,trunc,checked,rejected,hits,proofs,used)=scan 0 cands [] M.empty 0 M.empty 0 0 0 []
      witnessOf mp=[MapWitness k (either (const 0) length (sourceObjects c (mpSource mp))) (either (const []) snd (mapSceneFor mp c)) (runMapProgram mp x==Right y)
                     (case mapSceneFor mp c of Right (sc,_)->fmap rdGrid (renderScene sc M.empty)==fmap rdGrid (renderScene sc {stObjects=reverse (stObjects sc)} M.empty); _->True)
                     (either id (const "ok") (runMapProgram mp x)) | (k,((x,y),c))<-zip [0..] (zip pairs ctxs)]
      status | not avail = "MapSourceUnavailable"
             | not (null fits) = "InputProgramTrainExact"
             | trunc = "BudgetTruncated"
             | null cands = "NoCandidate"
             | otherwise = "NoFitInBoundedGrammar"
      reason=case fits of
        ((i,mp):_)->"map program #"++show i++" of "++show (length cands)++" renders every training output: "++mapProgramText mp
        []->if not avail then "no scene view on which every training input has an object" else if trunc then "map budget "++show budget++" exhausted" else "none of the "++show (length cands)++" bounded map programs renders every training output"
  in MapFit status reason (fmap snd (headMay fits)) (maybe [] witnessOf (fmap snd (headMay fits))) (length cands) rendered (fmap fst (headMay fits)) (M.toList fails) trunc avail (map snd (drop 1 fits)) pre checked rejected hits proofs used
  where headMay xs=case xs of (x:_)->Just x; []->Nothing

compText :: Component -> String
compText c=case c of KeepSource k->"KeepSource"++colT k; FillBBox n k->"FillBBox(+"++show n++")"++colT k; ShellAround n k->"ShellAround("++show n++")"++colT k; FillInterior k->"FillInterior"++colT k
  where colT k=case k of SourceColour->"[source colour]"; ConstColour x->"[colour "++show x++"]"
sourceText :: SourceSet -> String
sourceText s=case s of AllObjects v->"InputObjects@"++shortView v; ColourIs v c->"Filter(colour=="++show c++", InputObjects@"++shortView v++")"; ColourNot v c->"Filter(colour/="++show c++", InputObjects@"++shortView v++")"; AreaAtLeast v n->"Filter(area>="++show n++", InputObjects@"++shortView v++")"
mapProgramText :: MapProgram -> String
mapProgramText mp="Canvas("++(case mpCanvas mp of CanvasAsInput->"input size"; CanvasFixed w h->show w++"x"++show h)++", bg="++(case mpBg mp of BgAsInput->"input background"; BgFixed c->show c)++") U Map(["++concatMap (\c->compText c++";") (mpComponents mp)++"], "++sourceText (mpSource mp)++")"
mapProgramJSON :: MapProgram -> String
mapProgramJSON mp=jobj [("program",jstr "MapProgram"),("version",jstr mapVersion),("source",jstr (sourceText (mpSource mp))),("source_view",jstr (viewText (sourceView (mpSource mp))))
  ,("components",jarr (map (jstr . compText) (mpComponents mp))),("canvas",jstr (case mpCanvas mp of CanvasAsInput->"AsInput"; CanvasFixed w h->show w++"x"++show h)),("background",jstr (case mpBg mp of BgAsInput->"AsInput"; BgFixed c->show c))
  ,("cost",show (mapCost mp)),("text",jstr (mapProgramText mp))]
mapFitJSON :: MapFit -> String
mapFitJSON f=jobj [("status",jstr (mfStatus f)),("reason",jstr (mfReason f)),("program",jmaybe mapProgramJSON (mfProgram f)),("alternatives",jarr (map mapProgramJSON (mfAlternatives f)))
  ,("map_pruning",jobj [("complete_candidate_universe",show (mfCandidates f)),("complete_candidates_considered",show (mfBudgetUsed f)),("execution_budget_used",show (mfBudgetUsed f))
     ,("safe_prechecked",show (mfSafeChecked f)),("safe_rejected",show (mfSafeRejected f)),("cache_hits",show (mfCacheHits f)),("remaining",show (max 0 (mfCandidates f-mfBudgetUsed f)))
     ,("universe_consistent",jbool (mfBudgetUsed f<=mfCandidates f && mfSafeRejected f<=mfSafeChecked f))
     ,("budget_unit",jstr "one fixed-universe complete program considered, including safe rejects; rendered counts training-case renderer calls")
     ,("enumeration",jstr "legacy cost-sorted finite universe retained; lazy Map enumeration NotImplemented")
     ,("witnesses",jarr [jobj [("program",mapProgramJSON mp),("necessary_condition",jstr why),("source_filter_scope",jstr (sourceText (mpSource mp))),("rejected_program_count",show (1::Int)),("proof",jstr "mandatory pixels cannot be erased or overwritten; filter applied before checking; incomplete coverage never pruned")] | (mp,why)<-mfPruneWitnesses f])])
  ,("witness",jarr [jobj [("case_index",show (mwCase w)),("source_objects",show (mwSourceCount w)),("component_objects",jarr [jobj [("object",show i),("components_placed",jarr (map show ns))] | (i,ns)<-mwComponentPixels w]),("exact",jbool (mwExact w)),("order_invariant",jbool (mwOrderInvariant w)),("render",jstr (mwRender w))] | w<-mfWitness f])
  ,("candidates",show (mfCandidates f)),("rendered",show (mfRendered f)),("first_fit_index",jmaybe show (mfFirstFitIndex f)),("failures",jobj [(k,show n) | (k,n)<-mfFailures f]),("budget_truncated",jbool (mfTruncated f)),("source_available",jbool (mfSourceAvailable f))
  ,("prechecked_components",show (mfPrechecked f)),("precheck_note",jstr "a (source, component) pair is dropped when some pixel it paints disagrees with a training output (necessary condition of exactness, checked once per pair)")]
