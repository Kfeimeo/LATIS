-- LATIS Stage F0: the executable constructive DSL  f :: Scene -> Scene.
--
--   SetExpr     ::= ExtractObjects view | FilterSet Pred SetExpr
--   RefExpr     ::= SelectUnique (TheOnly | LargestArea | SmallestArea) SetExpr     -- 0 / >1 / tie  => SelectionError
--   AxisExpr    ::= Horizontal | Vertical | UniqueDisjointProjectionAxis            -- the relation axis is evaluated on the
--                                                                                    -- SELECTED input objects at run time
--   OrderExpr   ::= SortByMin                                                        -- along the resolved axis; equal keys => OrderError
--   GapExpr     ::= GapLiteral n (n >= 0)
--   AnchorExpr  ::= AnchorLiteral x y | AnchorFromObject RefExpr | AnchorKeepSource   -- KeepSource only for Place
--   CanvasExpr  ::= TightBounds | CanvasAsInput
--   BgExpr      ::= BgLiteral c | BgFromView
--   Constructor ::= Pack  { source :: SetExpr, axis, order, gap, anchor, align=AlignMin, canvas, background }
--                 | Place { source :: RefExpr, components :: [Component] (E5 KeepSource/FillBBox/ShellAround/FillInterior), anchor, canvas, background }
--   (MapEach / GroupTransform / Compose are NOT implemented in F0: the search reports them as NotImplemented families.)
--
-- Pack semantics (AlignMin): the ordered objects keep their Appearance; the
-- first object's bounding box starts at the anchor on both axes, the next
-- object's min along the axis is prev.max + 1 + gap, the perpendicular min is
-- the anchor's perpendicular coordinate.  TightBounds canvas = (max x + 1,
-- max y + 1) over the placed pixels; CanvasAsInput keeps the input canvas and
-- any placed pixel outside it is a LayoutError (checked here; the shared
-- renderer does not reject outside pixels).  Pixels are then rendered through
-- the unchanged E4 renderer (overlap = RenderError, never last-writer-wins).
--
-- The frozen program contains literals and input-evaluated expressions only:
-- no ObjectRef, no training case index, no observed output value.
module Synthesis.Collection.Construct.Program
  ( SetExpr(..), UniqueSel(..), RefExpr(..), AxisExpr(..), OrderExpr(..), GapExpr(..), AnchorExpr(..), CanvasExpr(..), BgExpr(..), AlignExpr(..)
  , Constructor(..), ConstructProgram(..), constructVersion, mkConstructProgram
  , Env, envFor, envScene, evalSet, evalRef, resolveAxis, orderObjects, packOrigins, placeComponents, placeComponentsViaE5
  , Placed(..), Execution(..), runConstruct, runConstructSeeded, runConstructEnv, runConstructProgram, paintPlaced, renderViaTemplate
  , programKind, programFamily, programText, programJSON, programCost, programCostParts, setText, refText, setView, refView
  , executionJSON
  ) where

import Latent.Grid
import Synthesis.Collection.Geometry.View (ViewId(..), viewText, allBackgroundViews)
import Synthesis.Collection.Geometry.Cover (PixelSet, Rect(..), pixelSetNormalize, boundsOfPixels, BoundsE(..))
import Synthesis.Collection.Region.ShapeMDL (evalShape)
import Synthesis.Collection.Output.Template (SceneT(..), CollectionT(..), ObjectT(..), IntExpr(..), ColourExpr(..), BackgroundT(..), renderScene, Rendered(..), shapeOfTemplate, evalInt)
import Synthesis.Collection.Output.MapConstruct (Component(..), ColourSpec(..), componentObject, maskToShape, mapCost)
import qualified Synthesis.Collection.Output.MapConstruct as MC
import Synthesis.Collection.Output.InputCtx (shortView)
import Synthesis.Collection.Construct.Types
import Synthesis.Collection.Construct.Scene
import Synthesis.Collection.Construct.Predicate
import Synthesis.Collection.Construct.F1Lang (F1Program, runF1Program, f1Text, f1JSON, f1Cost, F1Scene, runF1SceneProgram, f1SceneText, f1SceneJSON, f1SceneCost)
import Synthesis.Collection.Diagnostics (jstr, jobj, jarr, jbool, jmaybe, stableHash)
import qualified Data.Map as ML
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Data.List (sortOn, intercalate)

constructVersion :: String
constructVersion="F0-construct-v1: Pack(Filter/Extract, axis Literal|UniqueDisjointProjection, SortByMin, GapLiteral, Anchor Literal|FromObject, AlignMin, TightBounds|AsInput, Bg Literal|FromView) | Place(SelectUnique, E5 components, anchor Literal|FromObject|KeepSource); rendered by E4 renderScene"

-- ---------------------------------------------------------------- AST

data SetExpr = ExtractObjects ViewId | FilterSet Pred SetExpr deriving (Eq,Ord,Show)
data UniqueSel = TheOnly | LargestArea | SmallestArea deriving (Eq,Ord,Show)
data RefExpr = SelectUnique UniqueSel SetExpr deriving (Eq,Ord,Show)
data AxisExpr = Horizontal | Vertical | UniqueDisjointProjectionAxis deriving (Eq,Ord,Show)
data OrderExpr = SortByMin deriving (Eq,Ord,Show)
newtype GapExpr = GapLiteral Int deriving (Eq,Ord,Show)
data AnchorExpr = AnchorLiteral Int Int | AnchorFromObject RefExpr | AnchorKeepSource deriving (Eq,Ord,Show)
data CanvasExpr = TightBounds | CanvasAsInput deriving (Eq,Ord,Show)
data BgExpr = BgLiteral Int | BgFromView deriving (Eq,Ord,Show)
data AlignExpr = AlignMin deriving (Eq,Ord,Show)
data Constructor
  = Pack { pSource :: SetExpr, pAxis :: AxisExpr, pOrder :: OrderExpr, pGap :: GapExpr, pAnchor :: AnchorExpr, pAlign :: AlignExpr, pCanvas :: CanvasExpr, pBg :: BgExpr }
  | Place { plSource :: RefExpr, plComponents :: [Component], plAnchor :: AnchorExpr, plCanvas :: CanvasExpr, plBg :: BgExpr }
  -- Stage F1: a typed Scene program (Construct.F1Lang); executed by runF1Program
  | SceneF1 { sfProgram :: F1Program }
  -- a multi-layer F1 scene (unordered Paint layers on one canvas / base); executed by runF1SceneProgram
  | SceneF1Layers { sfScene :: F1Scene }
  deriving (Eq,Ord,Show)
data ConstructProgram = ConstructProgram { cpConstructor :: Constructor, cpId :: String, cpProvenance :: String } deriving (Eq,Ord,Show)
mkConstructProgram :: String -> Constructor -> ConstructProgram
mkConstructProgram prov c=ConstructProgram c (stableHash (show c)) prov

setView :: SetExpr -> ViewId
setView (ExtractObjects v)=v
setView (FilterSet _ s)=setView s
refView :: RefExpr -> ViewId
refView (SelectUnique _ s)=setView s

-- ---------------------------------------------------------------- environment (ONE input grid)

-- Scenes per view, built lazily and at most once per grid.
data Env = Env { envGrid :: Grid, envSeed :: Maybe Int, envScenes :: ML.Map ViewId (Either ConstructError InputScene) }
envFor :: Maybe Int -> Grid -> Env
envFor seed g=Env g seed (ML.fromList [(v,extractSceneSeeded seed v g) | v<-LegacyView:allBackgroundViews])
envScene :: Env -> ViewId -> Either ConstructError InputScene
envScene env v=ML.findWithDefault (Left (ViewError ("unknown view "++viewText v))) v (envScenes env)

-- ---------------------------------------------------------------- evaluation

evalSet :: Env -> SetExpr -> Either ConstructError (InputScene,[SceneObj])
evalSet env (ExtractObjects v)=do sc<-envScene env v; Right (sc,sceneObjects sc)
evalSet env (FilterSet p s)=do (sc,os)<-evalSet env s; Right (sc,[o | o<-os, evalPred sc p o])

evalRef :: Env -> RefExpr -> Either ConstructError (InputScene,SceneObj)
evalRef env (SelectUnique sel s)=do
  (sc,os)<-evalSet env s
  o<-case sel of
    TheOnly->case os of [o]->Right o; []->Left (SelectionError "TheOnly: no object"); _->Left (SelectionError ("TheOnly: not unique ("++show (length os)++" objects)"))
    LargestArea->extremum "LargestArea" (negate . objArea) os
    SmallestArea->extremum "SmallestArea" objArea os
  Right (sc,o)
  where
    extremum what f os=case sortOn f os of
      []->Left (SelectionError (what++": no object"))
      (a:b:_) | f a==f b->Left (SelectionError (what++": tie at area "++show (objArea a)))
      (a:_)->Right a

-- Axis of the selected objects: the relation axis succeeds only when EXACTLY
-- one of the two projections is pairwise disjoint; with fewer than two objects
-- the relation is undefined (AmbiguousAxis), never guessed.
resolveAxis :: AxisExpr -> [SceneObj] -> Either ConstructError (Axis,String)
resolveAxis Horizontal _=Right (AX,"literal Horizontal")
resolveAxis Vertical _=Right (AY,"literal Vertical")
resolveAxis UniqueDisjointProjectionAxis os
  | length os<2 = Left (AxisError ("AmbiguousAxis: "++show (length os)++" selected object(s), the projection relation needs at least two"))
  | otherwise = case (disjoint AX,disjoint AY) of
      (True,False)->Right (AX,"UniqueDisjointProjectionAxis: x-projections pairwise disjoint, y-projections not")
      (False,True)->Right (AY,"UniqueDisjointProjectionAxis: y-projections pairwise disjoint, x-projections not")
      (True,True)->Left (AxisError "AmbiguousAxis: both projections are pairwise disjoint")
      (False,False)->Left (AxisError "NoDisjointAxis: neither projection is pairwise disjoint")
  where disjoint ax=and [objMax ax a<objMin ax b || objMax ax b<objMin ax a | (i,a)<-zip [0::Int ..] os, (j,b)<-zip [0..] os, i<j]

-- Set -> List with a witness: SortByMin along the axis; equal keys are an
-- explicit OrderError (no reading order, no internal id, is ever used).
orderObjects :: Axis -> OrderExpr -> [SceneObj] -> Either ConstructError [SceneObj]
orderObjects ax SortByMin os=
  let keyed=sortOn fst [(objMin ax o,o) | o<-os]
      dup=[k | ((k,_),(k',_))<-zip keyed (drop 1 keyed), k==k']
  in case dup of
       (k:_)->Left (OrderError ("AmbiguousOrder: two selected objects share min "++axisText ax++" = "++show k))
       []->Right (map snd keyed)

-- Origins (new min x, min y of each normalised mask) of the packed layout.
packOrigins :: Axis -> Int -> (Int,Int) -> [SceneObj] -> [(SceneObj,(Int,Int))]
packOrigins ax gap (ax0,ay0) os=go (if ax==AX then ax0 else ay0) os
  where
    go _ []=[]
    go cursor (o:rest)=
      let extent=if ax==AX then objWidth o else objHeight o
          origin=if ax==AX then (cursor,ay0) else (ax0,cursor)
      in (o,origin):go (cursor+extent+gap) rest

data Placed = Placed { plRef :: ObjectRef, plColour :: Int, plPixels :: PixelSet, plOrigin :: (Int,Int), plSourceBounds :: Rect, plComponent :: String } deriving (Eq,Show)

-- Absolute pixels of the E5 components of one object (at the object's own position).
-- The pixel sets are computed directly from the object (KeepSource = own pixels, FillBBox k = bounding box grown by k,
-- ShellAround k = ring of thickness k around the bounding box, FillInterior = bounding-box cells the object does not
-- cover); `placeComponentsViaE5` goes through the unchanged E5 constructor and is kept for the differential unit test.
placeComponents :: [Component] -> SceneObj -> Either ConstructError [(String,Int,PixelSet)]
placeComponents comps o=fmap concat (sequence [one c | c<-comps])
  where
    Rect x0 y0 x1 y1=soBounds o
    colourOf k=case k of SourceColour->soColour o; ConstColour c->c
    box k=S.fromList [Coord x y | x<-[x0-k..x1+k], y<-[y0-k..y1+k]]
    one c=case c of
      KeepSource k->Right [(compText c,colourOf k,soPixels o) | not (S.null (soPixels o))]
      FillBBox n k->Right [(compText c,colourOf k,box n)]
      ShellAround n k | n<1->Left (LayoutError "ShellAround needs thickness >= 1")
                      | otherwise->Right [(compText c,colourOf k,S.difference (box n) (box 0))]
      FillInterior k->let px=S.difference (box 0) (soPixels o) in Right [(compText c,colourOf k,px) | not (S.null px)]
    compText c=case c of KeepSource k->"KeepSource"++colT k; FillBBox n k->"FillBBox(+"++show n++")"++colT k; ShellAround n k->"ShellAround("++show n++")"++colT k; FillInterior k->"FillInterior"++colT k
    colT k=case k of SourceColour->"[source colour]"; ConstColour x->"[colour "++show x++"]"

placeComponentsViaE5 :: [Component] -> SceneObj -> Either ConstructError [(String,Int,PixelSet)]
placeComponentsViaE5 comps o=fmap concat (sequence [one c | c<-comps])
  where
    one c=case componentObject c (sceneObjInfo o) of
      Left e->Left (LayoutError ("component "++show c++": "++e))
      Right Nothing->Right []
      Right (Just ob)->do
        sh<-either (Left . LayoutError) Right (shapeOfTemplate M.empty (otShape ob))
        local<-either (Left . LayoutError) Right (evalShape sh)
        px<-either (Left . LayoutError) Right (evalInt M.empty (otX ob)); py<-either (Left . LayoutError) Right (evalInt M.empty (otY ob))
        colour<-case otColour ob of CLit k->Right k; _->Left (LayoutError "component colour is not a literal")
        Right [(show c,colour,S.map (\(Coord x y)->Coord (x+px) (y+py)) local)]

data Execution = Execution
  { exScene :: InputScene, exSelected :: [SceneObj], exAxis :: Maybe (Axis,String), exOrder :: [ObjectRef], exAnchor :: (Int,Int), exAnchorWitness :: String
  , exPlaced :: [Placed], exCanvas :: Dimensions, exBackground :: Int, exGrid :: Grid } deriving (Eq,Show)

runConstructProgram :: ConstructProgram -> Grid -> Either String Grid
runConstructProgram p g=case cpConstructor p of
  SceneF1 fp->runF1Program fp g
  SceneF1Layers sc->runF1SceneProgram sc g
  _->either (Left . errorText) (Right . exGrid) (runConstruct p g)

runConstruct :: ConstructProgram -> Grid -> Either ConstructError Execution
runConstruct=runConstructSeeded Nothing

-- The seed only relabels the extractor's object refs (permutation-invariance tests).
runConstructSeeded :: Maybe Int -> ConstructProgram -> Grid -> Either ConstructError Execution
runConstructSeeded seed prog g=runConstructEnv (envFor seed g) prog

-- Execution against an already extracted environment (the search shares one
-- Env per training input; the semantics are those of runConstruct).
runConstructEnv :: Env -> ConstructProgram -> Either ConstructError Execution
runConstructEnv env prog=
  case cpConstructor prog of
    Pack src axisE ordE (GapLiteral gap) anchorE AlignMin canvasE bgE->do
      if gap<0 then Left (LayoutError "negative gap is not expressible in F0") else Right ()
      (sc,selected)<-evalSet env src
      if null selected then Left (SelectionError "Pack: the selected set is empty") else Right ()
      (ax,axWitness)<-resolveAxis axisE selected
      ordered<-orderObjects ax ordE selected
      (anchor,anchorW)<-anchorOf env anchorE Nothing
      let placed=[Placed (soRef o) (soColour o) (S.map (\(Coord x y)->Coord (x+ox) (y+oy)) (pixelSetNormalize (soPixels o))) (ox,oy) (soBounds o) "KeepAppearance" | (o,(ox,oy))<-packOrigins ax gap anchor ordered]
      finish sc selected (Just (ax,axWitness)) (map soRef ordered) anchor anchorW placed canvasE bgE
    Place ref comps anchorE canvasE bgE->do
      (sc,o)<-evalRef env ref
      parts<-placeComponents comps o
      if null parts then Left (LayoutError "Place: the components produce no pixel") else Right ()
      let allPx=S.unions [px | (_,_,px)<-parts]
          (mx,my)=case boundsOfPixels allPx of PixelBounds b->(rx0 b,ry0 b); EmptyBounds->(0,0)
      (anchor,anchorW)<-anchorOf env anchorE (Just (mx,my))
      let (dx,dy)=(fst anchor-mx,snd anchor-my)
          placed=[Placed (soRef o) colour (S.map (\(Coord x y)->Coord (x+dx) (y+dy)) px) (mx+dx,my+dy) (soBounds o) name | (name,colour,px)<-parts]
      finish sc [o] Nothing [soRef o] anchor anchorW placed canvasE bgE
    SceneF1 _->Left (NotImplemented "an F1 scene program has no F0 execution record; use runConstructProgram (runF1Program)")
    SceneF1Layers _->Left (NotImplemented "an F1 multi-layer scene has no F0 execution record; use runConstructProgram (runF1SceneProgram)")
  where
    anchorOf env e keep=case e of
      AnchorLiteral x y | x<0 || y<0->Left (LayoutError ("negative anchor "++show (x,y)))
                        | otherwise->Right ((x,y),"literal anchor "++show (x,y))
      AnchorFromObject r->do (_,o)<-evalRef env r; Right ((objMin AX o,objMin AY o),"anchor = top-left of "++refText r++" = "++show (objMin AX o,objMin AY o))
      AnchorKeepSource->case keep of
        Just p->Right (p,"KeepSource: the object's own position "++show p)
        Nothing->Left (ScopeError "AnchorKeepSource is only defined for Place")
    finish sc selected axisW order anchor anchorW placed canvasE bgE=do
      let px=S.unions (map plPixels placed)
      if S.null px then Left (LayoutError "empty construction") else Right ()
      let xs=[x | Coord x _<-S.toList px]; ys=[y | Coord _ y<-S.toList px]
      if minimum xs<0 || minimum ys<0 then Left (LayoutError "placed pixels have negative coordinates") else Right ()
      dims<-case canvasE of
        TightBounds->Right (Dimensions (maximum xs+1) (maximum ys+1))
        CanvasAsInput->let d=isCanvas sc in if maximum xs<gridWidth d && maximum ys<gridHeight d then Right d else Left (LayoutError ("OutsideCanvas: placed pixels exceed the input canvas "++show (gridWidth d,gridHeight d)))
      bg<-case bgE of
        BgLiteral c->Right c
        BgFromView->maybe (Left (ViewError ("BgFromView: "++viewText (isView sc)++" has no background colour"))) Right (isBackground sc)
      g<-paintPlaced dims bg placed
      Right (Execution sc selected axisW order anchor anchorW placed dims bg g)

-- Direct painter with the E4 renderer's pixel semantics (pairwise disjoint objects, canvas 1..30, background fill;
-- outside pixels were already rejected above).  `renderViaTemplate` is the template-AST path through the unchanged E4
-- renderer, kept for the differential unit test that checks both agree.
paintPlaced :: Dimensions -> Int -> [Placed] -> Either ConstructError Grid
paintPlaced dims bg placed=do
  let Dimensions w h=dims
  if w<1 || h<1 || w>30 || h>30 then Left (RenderError ("canvas "++show (w,h)++" outside 1..30")) else Right ()
  let sets=map plPixels placed
      total=sum (map S.size sets); union=S.unions sets
  if S.size union/=total then Left (RenderError ("objects overlap on "++show (total-S.size union)++" pixels (constructions place disjoint objects)")) else Right ()
  let painted=M.unions [M.fromSet (const (plColour p)) (plPixels p) | p<-placed]
  either (Left . RenderError) Right (mkGrid [[M.findWithDefault bg (Coord x y) painted | x<-[0..w-1]] | y<-[0..h-1]])
renderViaTemplate :: Dimensions -> Int -> [Placed] -> Either String Grid
renderViaTemplate dims bg placed=
  let objsT=[TSingle (TPlace sh (CLit (plColour p)) (ILit x) (ILit y)) | p<-placed, Just (sh,x,y)<-[maskToShape (plPixels p)]]
  in rdGrid <$> renderScene (TCanvas (ILit (gridWidth dims)) (ILit (gridHeight dims)) (BgLit bg) objsT) M.empty

-- ---------------------------------------------------------------- kind / text / cost / JSON

programKind :: ConstructProgram -> String
programKind p=case cpConstructor p of Pack{}->"constructive_group_pack"; Place{}->"constructive_select_place"; SceneF1{}->"constructive_f1_scene"; SceneF1Layers{}->"constructive_f1_layers"
programFamily :: ConstructProgram -> String
programFamily p=case cpConstructor p of Pack{}->"GroupPreserve+Pack"; Place{}->"SelectUnique+Place"; SceneF1{}->"F1Scene(Once|With|MapEach Paint)"; SceneF1Layers{}->"F1Scene(layers of Once|With|MapEach Paint)"

setText :: SetExpr -> String
setText (ExtractObjects v)="Objects@"++shortView v
setText (FilterSet p s)="Filter("++predText p++", "++setText s++")"
refText :: RefExpr -> String
refText (SelectUnique sel s)="SelectUnique["++show sel++"]("++setText s++")"
anchorText :: AnchorExpr -> String
anchorText a=case a of AnchorLiteral x y->"("++show x++","++show y++")"; AnchorFromObject r->"topLeftOf "++refText r; AnchorKeepSource->"KeepSource"
compText :: Component -> String
compText c=case c of KeepSource k->"KeepSource"++colT k; FillBBox n k->"FillBBox(+"++show n++")"++colT k; ShellAround n k->"ShellAround("++show n++")"++colT k; FillInterior k->"FillInterior"++colT k
  where colT k=case k of SourceColour->"[source colour]"; ConstColour x->"[colour "++show x++"]"
programText :: ConstructProgram -> String
programText p=case cpConstructor p of
  Pack src ax o (GapLiteral g) an AlignMin cv bg->"Pack("++setText src++", axis="++show ax++", order="++show o++", gap="++show g++", anchor="++anchorText an++", align=Min, canvas="++show cv++", bg="++bgT bg++")"
  Place r comps an cv bg->"Place("++refText r++", ["++intercalate "; " (map compText comps)++"], anchor="++anchorText an++", canvas="++show cv++", bg="++bgT bg++")"
  SceneF1 fp->f1Text fp
  SceneF1Layers sc->f1SceneText sc
  where bgT b=case b of BgLiteral c->show c; BgFromView->"FromView"

-- Frozen integer costs (structure, never tuned per task):
--   Pack 3, Place 3; Extract 1; Filter = predicate cost; SelectUnique 1 + 1 (selector);
--   axis literal 1 / relation 2; order 1; gap 1; anchor literal 1 / from object 2 + ref / keep 1;
--   canvas 1; background literal 2 / from view 1; components as E5 mapCost (2 + thickness + constant colour).
programCostParts :: ConstructProgram -> [(String,Int)]
programCostParts p=case cpConstructor p of
  Pack src ax _ _ an _ cv bg->[("constructor",3),("source",setCost src),("axis",case ax of UniqueDisjointProjectionAxis->2; _->1),("order",1),("gap",1),("anchor",anchorCost an),("canvas",canvasCost cv),("background",bgCost bg)]
  Place r comps an cv bg->[("constructor",3),("source",refCost r),("components",mapCost (MC.MapProgram (MC.AllObjects LegacyView) comps MC.CanvasAsInput MC.BgAsInput)-3),("anchor",anchorCost an),("canvas",canvasCost cv),("background",bgCost bg)]
  SceneF1 fp->[("f1_program_shared",f1Cost fp)]
  SceneF1Layers sc->[("f1_scene_shared",f1SceneCost sc)]
  where
    setCost (ExtractObjects _)=1
    setCost (FilterSet q s)=predCost q+setCost s
    refCost (SelectUnique _ s)=2+setCost s
    anchorCost a=case a of AnchorLiteral _ _->1; AnchorFromObject r->2+refCost r; AnchorKeepSource->1
    canvasCost _=1
    bgCost b=case b of BgLiteral _->2; BgFromView->1
programCost :: ConstructProgram -> Int
programCost=sum . map snd . programCostParts

setJSON :: SetExpr -> String
setJSON (ExtractObjects v)=jobj [("kind",jstr "ExtractObjects"),("view",jstr (viewText v))]
setJSON (FilterSet p s)=jobj [("kind",jstr "Filter"),("predicate",predJSON p),("set",setJSON s)]
refJSON :: RefExpr -> String
refJSON (SelectUnique sel s)=jobj [("kind",jstr "SelectUnique"),("selector",jstr (show sel)),("set",setJSON s)]
anchorJSON :: AnchorExpr -> String
anchorJSON a=case a of AnchorLiteral x y->jobj [("kind",jstr "Literal"),("x",show x),("y",show y)]; AnchorFromObject r->jobj [("kind",jstr "FromObject"),("ref",refJSON r)]; AnchorKeepSource->jobj [("kind",jstr "KeepSource")]
compJSON :: Component -> String
compJSON c=case c of
  KeepSource k->jobj [("kind",jstr "KeepSource"),("colour",colJ k)]
  FillBBox n k->jobj [("kind",jstr "FillBBox"),("expand",show n),("colour",colJ k)]
  ShellAround n k->jobj [("kind",jstr "ShellAround"),("thickness",show n),("colour",colJ k)]
  FillInterior k->jobj [("kind",jstr "FillInterior"),("colour",colJ k)]
  where colJ k=case k of SourceColour->jobj [("kind",jstr "Source")]; ConstColour x->jobj [("kind",jstr "Const"),("value",show x)]
programJSON :: ConstructProgram -> String
programJSON p=jobj ([("program",jstr "ConstructProgram"),("version",jstr constructVersion),("program_id",jstr (cpId p)),("provenance",jstr (cpProvenance p)),("program_kind",jstr (programKind p)),("family",jstr (programFamily p))
  ,("text",jstr (programText p)),("cost",show (programCost p)),("cost_parts",jobj [(k,show v) | (k,v)<-programCostParts p]),("inputs_only",jbool True)
  ,("note",jstr "runConstructProgram :: ConstructProgram -> Grid -> Either String Grid; the AST holds literals and input-evaluated selectors/relations only")]
  ++case cpConstructor p of
    Pack src ax o (GapLiteral g) an AlignMin cv bg->[("constructor",jstr "Pack"),("source",setJSON src),("axis",jstr (show ax)),("order",jstr (show o)),("gap",show g),("anchor",anchorJSON an),("align",jstr "AlignMin"),("canvas",jstr (show cv)),("background",bgJ bg)]
    Place r comps an cv bg->[("constructor",jstr "Place"),("source",refJSON r),("components",jarr (map compJSON comps)),("anchor",anchorJSON an),("canvas",jstr (show cv)),("background",bgJ bg)]
    SceneF1 fp->[("constructor",jstr "SceneF1"),("f1",f1JSON fp)]
    SceneF1Layers sc->[("constructor",jstr "SceneF1Layers"),("f1_scene",f1SceneJSON sc)])
  where bgJ b=case b of BgLiteral c->jobj [("kind",jstr "Literal"),("value",show c)]; BgFromView->jobj [("kind",jstr "FromView")]

-- Witness chain of one execution: GroupObserved -> Selector -> Relation -> Order -> Placement -> Render.
executionJSON :: Execution -> String
executionJSON ex=jobj
  [("scene",sceneJSONF0 (exScene ex))
  ,("selected",jarr [show (refIndex (soRef o)) | o<-exSelected ex]),("selected_bag",bagJSON (bagOf (exSelected ex)))
  ,("relation",jmaybe (\(ax,w)->jobj [("axis",jstr (axisText ax)),("witness",jstr w)]) (exAxis ex))
  ,("order",jarr [show (refIndex r) | r<-exOrder ex])
  ,("anchor",jarr [show (fst (exAnchor ex)),show (snd (exAnchor ex))]),("anchor_witness",jstr (exAnchorWitness ex))
  ,("placements",jarr [jobj [("ref",show (refIndex (plRef p))),("component",jstr (plComponent p)),("colour",show (plColour p)),("origin",jarr [show (fst (plOrigin p)),show (snd (plOrigin p))])
      ,("source_bounds",jarr (map show [rx0 (plSourceBounds p),ry0 (plSourceBounds p),rx1 (plSourceBounds p),ry1 (plSourceBounds p)])),("pixels",show (S.size (plPixels p)))] | p<-exPlaced ex])
  ,("canvas",jarr [show (gridWidth (exCanvas ex)),show (gridHeight (exCanvas ex))]),("background",show (exBackground ex))
  ,("rendered",jarr [jarr (map show row) | row<-rows (exGrid ex)])
  ,("pixel_provenance",jarr [jobj [("ref",show (refIndex (plRef p))),("cells",show (S.size (plPixels p)))] | p<-exPlaced ex])]
