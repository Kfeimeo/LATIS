-- LATIS Stage F1: the typed constructive language  f :: Scene -> Scene.
--
--   View      ::= F1View ViewId (Mono4 | Mono8)       single-colour 4- / 8-connected objects under one background hypothesis
--   SetE      ::= Objects View | Filter Pred SetE
--   ObjE      ::= Var                                  (the MapEach binder)
--               | Unique (TheOnly|LargestArea|SmallestArea) SetE   0 / >1 / tie => SelectionError
--   IntE      ::= Lit n | Count SetE | NumColours SetE | Width ObjE | Height ObjE
--   ColE      ::= Lit c | ColourOf ObjE | ViewBg View
--   PartE     ::= Part axis n i      the i-th of n equal parts of the input canvas along axis; when
--                                    L = n*p + (n-1) the parts are separated by uniform 1-cell lines
--                                    (the two cases are exclusive: L = 0 vs L = -1 mod n)
--   ShapeE    ::= ObjMask ObjE (frame = object bbox) | InCanvas ObjE (frame = canvas) | SetMask SetE (canvas)
--               | PartMask SetE PartE (frame = part) | Node NodeK ObjE Interp (a node of the object's Shape AST)
--               | Rect IntE IntE | Diag IntE Dir | FrameOf ShapeE | RowBand ObjE | ColBand ObjE (canvas)
--               | Union ShapeE ShapeE | Diff ShapeE ShapeE      (operands must share their frame)
--               | Mul ShapeE ShapeE                             (block replacement over frames: (wa*wb, ha*hb))
--               | Transform D4 ShapeE     (the eight symmetries of the frame; quarter turns / transpositions swap the frame extents)
--               | Translate IntE IntE ShapeE  (shift the cells inside the SAME frame; a cell leaving the frame is a LayoutError)
--               | Concat axis ShapeE ShapeE   (frames side by side along the axis; the other extent must agree)
--               | Intersect ShapeE ShapeE     (operands must share their frame)
--   The geometry operators obey exact identities (D4 composition, T(Union a b) = Union (T a) (T b), ...);
--   `normalizeShape` rewrites to one normal form and `shapeNormalTop` is the generator-side test.
--   CoordE    ::= Origin | Keep ObjE (min) | MaxPt ObjE (max) | Centre ObjE (centre point; odd extent only)
--               | After ObjE (max+1) | Before ObjE (min - shape extent)      one per axis; the shape's frame
--                                                                             origin is placed at the point
--   Program   ::= Scene { canvas = AsInput | LayerFrame, base = KeepInput | Blank ColE,
--                         layer = Paint (Once | With ObjE | MapEach SetE) ShapeE ColE (CoordE, CoordE) }
--   (With x = <unique object> defines the selected object once; x is a unit-cost reference)
--
-- A shape value is (frame width, frame height, cells inside the frame).  Paint
-- puts the frame's origin at the position; every binding of MapEach paints
-- independently (a set has no order: two bindings painting one cell with
-- different colours is a RenderError, never last-writer-wins); painted cells
-- outside the canvas are a LayoutError; the base is the input grid
-- (KeepInput, same canvas only) or a blank canvas, and the paint overwrites it.
-- LayerFrame: the canvas is the frame of the painted shape (equal on every
-- binding) and the position must be the origin.
--
--   Scene     ::= F1Scene { canvas, base, layers = [Paint scope ShapeE ColE (CoordE, CoordE)] }
--   A multi-layer scene paints every layer on the same canvas / base.  Layers are an unordered
--   set in this version: two layers painting one cell with different colours is a RenderError
--   (no last-writer-wins), so the order of the layers never changes the result.  A one-layer
--   scene is exactly an F1Program (same interpreter, same cost).
--
-- Cost: unit cost per AST node; a repeated sub-term is counted in full once
-- and by one reference afterwards (`f1Cost` = shared-definition cost).  The
-- Shape cost of node references (leaves of the AST interpretation) is added
-- by the search from the training objects (it is a property of the
-- hypothesis, not of the program text).
module Synthesis.Collection.Construct.F1Lang
  ( Conn(..), F1View(..), f1ViewText, f1ViewShort, allF1Views, extractF1, extractF1Seeded
  , SetE(..), ObjE(..), ObjectRole(..), relatedObjects, IntE(..), ColE(..), PartE(..), Interp(..), InterpretationPolicy(..), interpretExplicit, ShapeE(..), CoordE(..), CanvasF(..), BaseE(..), ScopeE(..), F1Program(..)
  , ShapeV, F1Env, f1Env, f1EnvScene, Binding(..), evalSetF1, evalObjF1, evalIntF1, evalColF1, evalShapeF1, evalCoord, partRect
  , F1Exec(..), runF1, runF1Env, runF1Program, f1Cost, f1TreeCost, f1Text, f1JSON, setTextF1, objTextF1, shapeTextF1, colTextF1, intTextF1, coordTextF1
  , shapeHome, ShapeKind(..), shapeKind, f1LangVersion, interpCfg, shapeSharedCost, skeletonTreeCost, completionLowerBound
  , D4(..), normalizeShape, shapeNormalTop, shapeUsesGeometry
  , F1Layer(..), F1Scene(..), sceneOfProgram, layerOfProgram, programOfLayer, runF1Scene, runF1SceneEnv, runF1SceneProgram
  , f1SceneCost, f1SceneTreeCost, f1SceneText, f1SceneJSON
  ) where

import Latent.Grid
import Synthesis.Collection.Geometry.View (ViewId(..), viewText, allBackgroundViews)
import Synthesis.Collection.Geometry.Cover (PixelSet, Rect(..), boundsOfPixels, BoundsE(..))
import Synthesis.Collection.Construct.Types
import Synthesis.Collection.Construct.Scene (extractSceneSeeded)
import Synthesis.Collection.Construct.Predicate
import Synthesis.Collection.Construct.ShapeAlg
import Synthesis.Collection.Construct.D4
import Synthesis.Collection.Output.InputCtx (shortView)
import Synthesis.Collection.Diagnostics (jstr, jobj, jarr)
import qualified Data.Map as ML
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Data.List (sortOn, nub, foldl')

f1LangVersion :: String
f1LangVersion="F1-lang-v2: Scene(AsInput|LayerFrame, KeepInput|Blank, Paint(Once|MapEach, ShapeE, ColE, Pos)); geometry: Transform(D4)|Translate|Concat|Intersect; "++shapeAlgVersion

-- ---------------------------------------------------------------- views

data Conn = Mono4 | Mono8 deriving (Eq,Ord,Show)
data F1View = F1View { fvBase :: ViewId, fvConn :: Conn } deriving (Eq,Ord,Show)
f1ViewText :: F1View -> String
f1ViewText (F1View v c)=viewText v++"/"++show c
f1ViewShort :: F1View -> String
f1ViewShort (F1View v c)=shortView v++(if c==Mono8 then "/8" else "")
allF1Views :: Bool -> [F1View]
allF1Views mono8=[F1View v Mono4 | v<-vs]++(if mono8 then [F1View v Mono8 | v<-vs] else [])
  where vs=LegacyView:allBackgroundViews

extractF1 :: F1View -> Grid -> Either ConstructError InputScene
extractF1=extractF1Seeded Nothing

-- Mono8 merges the Mono4 components of one colour that touch diagonally (the
-- merged instance keeps the smallest ref; refs remain opaque runtime identities).
extractF1Seeded :: Maybe Int -> F1View -> Grid -> Either ConstructError InputScene
extractF1Seeded seed (F1View v Mono4) g=extractSceneSeeded seed v g
extractF1Seeded seed (F1View v Mono8) g=do
  sc<-extractSceneSeeded seed v g
  let objs=sceneObjects sc
      owner=M.fromList [(p,(soColour o,soRef o)) | o<-objs, p<-S.toList (soPixels o)]
      byRef=M.fromList [(soRef o,o) | o<-objs]
      nbrs o=nub [r | Coord x y<-S.toList (soPixels o), (dx,dy)<-[(1,1),(1,-1),(-1,1),(-1,-1)]
                    , Just (c,r)<-[M.lookup (Coord (x+dx) (y+dy)) owner], c==soColour o, r/=soRef o]
      adj=M.fromList [(soRef o,nbrs o) | o<-objs]
      comps=go S.empty (M.keys byRef)
      go _ []=[]
      go seen (r:rs) | S.member r seen = go seen rs
                     | otherwise = let c=flood S.empty [r] in c:go (S.union seen c) rs
      flood seen []=seen
      flood seen (r:q) | S.member r seen = flood seen q
                       | otherwise = flood (S.insert r seen) (M.findWithDefault [] r adj++q)
      merged=[ mkSceneObj (S.findMin c) (soColour (byRef M.! S.findMin c)) px b
             | c<-comps, let px=S.unions [soPixels (byRef M.! r) | r<-S.toList c], PixelBounds b<-[boundsOfPixels px] ]
  Right sc {isObjects=M.fromList [(soRef o,o) | o<-merged]}

-- ---------------------------------------------------------------- AST

data SetE = SObjects F1View | SFilter Pred SetE deriving (Eq,Ord,Show)
data ObjectRole = RightMate | LeftMate | AboveMate | BelowMate | SmallestContainer deriving (Eq,Ord,Show,Enum,Bounded)
data ObjE = OVar | OUnique UniqueSelF1 SetE | ORelated ObjectRole ObjE deriving (Eq,Ord,Show)

-- Directional mates have the same colour and overlapping perpendicular
-- projections. Containers use strict bounding-box containment. References
-- are compared only within the anchor's view and never by enumeration order.
relatedObjects :: ObjectRole -> SceneObj -> [SceneObj] -> [SceneObj]
relatedObjects role anchor objects=filter matches objects
  where
    Rect ax ay bx by=soBounds anchor
    overlap a b c d=max a c<=min b d
    matches candidate
      | soRef candidate==soRef anchor=False
      | otherwise=
          let Rect x y u v=soBounds candidate
              sameColour=soColour candidate==soColour anchor
          in case role of
            RightMate->sameColour && x>bx && overlap ay by y v
            LeftMate->sameColour && u<ax && overlap ay by y v
            AboveMate->sameColour && v<ay && overlap ax bx x u
            BelowMate->sameColour && y>by && overlap ax bx x u
            SmallestContainer->x<=ax && y<=ay && u>=bx && v>=by && (x,y,u,v)/=(ax,ay,bx,by)
type UniqueSelF1 = Int   -- 0 TheOnly, 1 LargestArea, 2 SmallestArea (kept numeric so that the F0 selector type is not re-exported)
data IntE = ILit Int | ICount SetE | INumColours SetE | IWidth ObjE | IHeight ObjE | INeg IntE deriving (Eq,Ord,Show)
data ColE = CLitF Int | CColourOf ObjE | CViewBg F1View deriving (Eq,Ord,Show)
data PartE = Part Axis Int Int deriving (Eq,Ord,Show)
-- How a node reference is interpreted: Mul normal forms in the universe, and whether a bounded
-- non-minimal interpretation may be queried when no minimal AST has the node.
data InterpretationPolicy = BBoxDifference | SmallestLeftFactor | LargestLeftFactor deriving (Eq,Ord,Show)
data Interp = Interp { niMul :: Bool, niOnDemand :: Bool }
            | ExplicitInterp { niMul :: Bool, niOnDemand :: Bool, niPolicy :: InterpretationPolicy }
            deriving (Eq,Ord,Show)

-- Input-executable policies, never per-training-example AST indices. Both
-- factor projections choose the SAME decomposition under a policy. Dimensions
-- break equal-area ties, so selection is independent of enumeration order.
interpretExplicit :: InduceCfg -> InterpretationPolicy -> NodeK -> PixelSet -> Either String (NodeValue,Int)
interpretExplicit cfg policy k px=case policy of
  BBoxDifference | k `elem` [NSub,NMinuend]->onDemandNode cfg k px
                 | otherwise->Left "InterpretationNodeMismatch"
  _ | k `notElem` [NLeft,NRight]->Left "InterpretationNodeMismatch"
    | not (icMul cfg)->Left "NoMulInterpretation"
    | otherwise->case sortOn (\(a,_)->let (w,h)=maskDims a in (w*h,w,h)) (mulFactorizations (normalizeMask px)) of
        []->Left "NoMulInterpretation"
        first:rest->let (a,b)=case policy of SmallestLeftFactor->first; _->foldl' (\_ next->next) first rest
            in case (inCost (induceMask cfg a),inCost (induceMask cfg b)) of
              (Just ca,Just cb)->let part=if k==NLeft then a else b; (w,h)=maskDims part in Right ((w,h,part),ca+cb)
              _->Left "InterpretationAboveBudget"
data ShapeE
  = HObj ObjE | HInCanvas ObjE | HSet SetE | HPart SetE PartE | HNode NodeK ObjE Interp
  | HRect IntE IntE | HDiag IntE Dir | HFrame ShapeE | HRowBand ObjE | HColBand ObjE
  | HUnion ShapeE ShapeE | HDiff ShapeE ShapeE | HMul ShapeE ShapeE
  | HTransform D4 ShapeE | HTranslate IntE IntE ShapeE | HConcat Axis ShapeE ShapeE | HIntersect ShapeE ShapeE
  deriving (Eq,Ord,Show)
data CoordE = COrigin | CKeep ObjE | CMaxPt ObjE | CCentre ObjE | CAfter ObjE | CBefore ObjE deriving (Eq,Ord,Show)
data CanvasF = FAsInput | FLayerFrame deriving (Eq,Ord,Show)
data BaseE = BKeepInput | BBlank ColE deriving (Eq,Ord,Show)
data ScopeE = Once | With ObjE | MapEach SetE deriving (Eq,Ord,Show)
data F1Program = F1Program { fpCanvas :: CanvasF, fpBase :: BaseE, fpScope :: ScopeE, fpShape :: ShapeE, fpColour :: ColE, fpPos :: (CoordE,CoordE) } deriving (Eq,Ord,Show)
-- Multi-layer scenes: one canvas and base, several Paint layers.
data F1Layer = F1Layer { flScope :: ScopeE, flShape :: ShapeE, flColour :: ColE, flPos :: (CoordE,CoordE) } deriving (Eq,Ord,Show)
data F1Scene = F1Scene { fsCanvas :: CanvasF, fsBase :: BaseE, fsLayers :: [F1Layer] } deriving (Eq,Ord,Show)
layerOfProgram :: F1Program -> F1Layer
layerOfProgram p=F1Layer (fpScope p) (fpShape p) (fpColour p) (fpPos p)
sceneOfProgram :: F1Program -> F1Scene
sceneOfProgram p=F1Scene (fpCanvas p) (fpBase p) [layerOfProgram p]
programOfLayer :: CanvasF -> BaseE -> F1Layer -> F1Program
programOfLayer cv bs l=F1Program cv bs (flScope l) (flShape l) (flColour l) (flPos l)

-- Frame kinds (the static type of a shape's coordinate frame).
data ShapeKind = KCanvas | KPart | KObj ObjE | KFree deriving (Eq,Ord,Show)
shapeKind :: ShapeE -> ShapeKind
shapeKind s=case s of
  HObj o->KObj o; HNode k o _ | k `elem` [NSub,NMinuend,NOverlap]->KObj o; HNode{}->KFree
  HInCanvas _->KCanvas; HSet _->KCanvas; HRowBand _->KCanvas; HColBand _->KCanvas; HPart _ _->KPart
  HRect{}->KFree; HDiag{}->KFree; HFrame a->shapeKind a; HUnion a _->shapeKind a; HDiff a _->shapeKind a; HMul{}->KFree
  -- a symmetry that keeps the frame extents keeps the frame kind; a quarter turn / transposition yields a free frame
  HTransform d a->if d4Swaps d then KFree else shapeKind a
  HTranslate _ _ a->shapeKind a; HConcat{}->KFree; HIntersect a _->shapeKind a
-- The object a free / object-framed shape belongs to (its natural anchor).
shapeHome :: ShapeE -> Maybe ObjE
shapeHome s=case s of
  HObj o->Just o; HNode _ o _->Just o; HFrame a->shapeHome a; HUnion a b->firstJust (shapeHome a) (shapeHome b); HDiff a _->shapeHome a
  HMul a b->firstJust (shapeHome a) (shapeHome b); HRect a b->firstJust (intHome a) (intHome b)
  HTransform _ a->shapeHome a; HTranslate _ _ a->shapeHome a; HConcat _ a b->firstJust (shapeHome a) (shapeHome b); HIntersect a _->shapeHome a
  _->Nothing
  where firstJust (Just x) _=Just x
        firstJust Nothing y=y
        intHome i=case i of IWidth o->Just o; IHeight o->Just o; _->Nothing

interpCfg :: Conn -> Interp -> InduceCfg
interpCfg conn ip=induceCfgDefault {icDiag=conn==Mono8,icMul=niMul ip}

-- ---------------------------------------------------------------- environment

selectRelated :: ObjectRole -> SceneObj -> [SceneObj] -> Either ConstructError SceneObj
selectRelated role anchor objects=case selected of
  [target]->Right target
  []->Left (SelectionError (show role++": no matching object"))
  _->Left (SelectionError (show role++": ambiguous ("++show (length selected)++" candidates)"))
  where
    candidates=relatedObjects role anchor objects
    area object=let Rect x y u v=soBounds object in (u-x+1)*(v-y+1)
    selected=case role of
      SmallestContainer->case sortOn area candidates of
        []->[]
        first:rest->first:takeWhile ((==area first) . area) rest
      _->candidates

type ShapeV = (Int,Int,PixelSet)
data F1Env = F1Env
  { feGrid :: Grid
  , feScenes :: ML.Map F1View (Either ConstructError InputScene)
  , feRelated :: ML.Map (F1View,ObjectRole,ObjectRef) (Either ConstructError SceneObj)
  }
f1Env :: Maybe Int -> Grid -> F1Env
f1Env seed g=F1Env g scenes relations
  where
    scenes=ML.fromList [(v,extractF1Seeded seed v g) | v<-allF1Views True]
    relations=ML.fromList
      [((view,role,soRef object),selectRelated role object (sceneObjects scene))
      | (view,Right scene)<-ML.toList scenes,object<-sceneObjects scene,role<-[minBound..maxBound]]
f1EnvScene :: F1Env -> F1View -> Either ConstructError InputScene
f1EnvScene env v=ML.findWithDefault (Left (ViewError "unknown view")) v (feScenes env)

-- the MapEach binder: the bound instance and the view it came from
data Binding = Binding { bView :: F1View, bObj :: SceneObj } deriving (Eq,Show)

evalSetF1 :: F1Env -> SetE -> Either ConstructError (F1View,InputScene,[SceneObj])
evalSetF1 env (SObjects v)=do sc<-f1EnvScene env v; Right (v,sc,sceneObjects sc)
evalSetF1 env (SFilter p s)=do (v,sc,os)<-evalSetF1 env s; Right (v,sc,[o | o<-os, evalPred sc p o])

evalObjF1 :: F1Env -> Maybe Binding -> ObjE -> Either ConstructError (F1View,SceneObj)
evalObjF1 _ b OVar=maybe (Left (ScopeError "Var outside MapEach")) (\(Binding v o)->Right (v,o)) b
evalObjF1 env binding (ORelated role anchor)=do
  (view,object)<-evalObjF1 env binding anchor
  target<-ML.findWithDefault (Left (SelectionError "relation anchor unavailable")) (view,role,soRef object) (feRelated env)
  Right (view,target)
evalObjF1 env _ (OUnique sel s)=do
  (v,_,os)<-evalSetF1 env s
  o<-case sel of
    0->case os of [o]->Right o; []->Left (SelectionError "TheOnly: no object"); _->Left (SelectionError ("TheOnly: not unique ("++show (length os)++" objects)"))
    1->extremum "LargestArea" (negate . objArea) os
    _->extremum "SmallestArea" objArea os
  Right (v,o)
  where extremum what f os=case sortOn f os of
          []->Left (SelectionError (what++": no object"))
          (a:b:_) | f a==f b->Left (SelectionError (what++": tie at area "++show (objArea a)))
          (a:_)->Right a

evalIntF1 :: F1Env -> Maybe Binding -> IntE -> Either ConstructError Int
evalIntF1 env b i=case i of
  ILit n->Right n
  ICount s->do (_,_,os)<-evalSetF1 env s; Right (length os)
  INumColours s->do (_,_,os)<-evalSetF1 env s; Right (length (nub (map soColour os)))
  IWidth o->do (_,x)<-evalObjF1 env b o; Right (objWidth x)
  IHeight o->do (_,x)<-evalObjF1 env b o; Right (objHeight x)
  INeg j->negate <$> evalIntF1 env b j

evalColF1 :: F1Env -> Maybe Binding -> ColE -> Either ConstructError Int
evalColF1 env b c=case c of
  CLitF k->Right k
  CColourOf o->do (_,x)<-evalObjF1 env b o; Right (soColour x)
  CViewBg v->do sc<-f1EnvScene env v; maybe (Left (ViewError ("ViewBg: "++f1ViewText v++" has no background colour"))) Right (isBackground sc)

-- Part rectangle (x, y, w, h) inside the input canvas.
partRect :: Grid -> PartE -> Either ConstructError (Int,Int,Int,Int)
partRect g (Part ax n i)
  | n<2 || i<0 || i>=n = Left (LayoutError "Part: needs n >= 2 and 0 <= i < n")
  | len `mod` n==0 = let p=len `div` n in Right (place (i*p) p)
  | (len-(n-1)) `mod` n==0 && len>n-1 =
      let p=(len-(n-1)) `div` n; seps=[k*(p+1)-1 | k<-[1..n-1]]
          uniform s=length (nub [c | Coord x y<-lineCells s, Just c<-[cell g (Coord x y)]])==1
      in if all uniform seps then Right (place (i*(p+1)) p) else Left (LayoutError "Part: the separator lines are not uniform")
  | otherwise = Left (LayoutError ("Part: length "++show len++" is not divisible into "++show n++" parts"))
  where
    Dimensions w h=dimensions g
    len=if ax==AX then w else h
    place s p=if ax==AX then (s,0,p,h) else (0,s,w,p)
    lineCells s=if ax==AX then [Coord s y | y<-[0..h-1]] else [Coord x s | x<-[0..w-1]]

evalShapeF1 :: F1Env -> Maybe Binding -> ShapeE -> Either ConstructError ShapeV
evalShapeF1 env b s=case s of
  HObj o->do (_,x)<-evalObjF1 env b o; let Rect x0 y0 _ _=soBounds x in Right (objWidth x,objHeight x,S.map (\(Coord a c)->Coord (a-x0) (c-y0)) (soPixels x))
  HInCanvas o->do (_,x)<-evalObjF1 env b o; Right (cw,ch,soPixels x)
  HSet st->do (_,_,os)<-evalSetF1 env st; Right (cw,ch,S.unions (map soPixels os))
  HPart st p->do
    (_,_,os)<-evalSetF1 env st
    (px,py,pw,ph)<-partRect g p
    let cells=S.fromList [Coord (x-px) (y-py) | Coord x y<-S.toList (S.unions (map soPixels os)), x>=px, x<px+pw, y>=py, y<py+ph]
    Right (pw,ph,cells)
  HNode k o ip->do
    (v,x)<-evalObjF1 env b o
    let Rect x0 y0 _ _=soBounds x
        local=S.map (\(Coord a c)->Coord (a-x0) (c-y0)) (soPixels x)
        cfg=interpCfg (fvConn v) ip
        ind=induceMask cfg local
    case ip of
      ExplicitInterp _ _ policy->either (Left . LayoutError . ("node "++)) (Right . fst) (interpretExplicit cfg policy k local)
      Interp{}->case resolveNode (objWidth x,objHeight x) k (inASTs ind) of
        Right nv->Right nv
        Left e | niOnDemand ip && take 15 e=="NodeUnavailable" -> either (Left . LayoutError . ("node "++)) (Right . fst) (onDemandNode cfg k local)
               | otherwise -> Left (LayoutError ("node "++e))
  HRect i j->do a<-evalIntF1 env b i; c<-evalIntF1 env b j; if a<1 || c<1 || a>30 || c>30 then Left (LayoutError ("Rect "++show (a,c)++" outside 1..30")) else Right (a,c,S.fromList [Coord x y | x<-[0..a-1], y<-[0..c-1]])
  HDiag i d->do n<-evalIntF1 env b i; if n<2 || n>30 then Left (LayoutError ("Diag length "++show n)) else Right (n,n,evalAST (ADiag 0 0 n d))
  HFrame a->do (w,h,_)<-evalShapeF1 env b a; Right (w,h,S.fromList [Coord x y | x<-[0..w-1], y<-[0..h-1]])
  HRowBand o->do (_,x)<-evalObjF1 env b o; let Rect _ y0 _ y1=soBounds x in Right (cw,ch,S.fromList [Coord a c | a<-[0..cw-1], c<-[y0..y1]])
  HColBand o->do (_,x)<-evalObjF1 env b o; let Rect x0 _ x1 _=soBounds x in Right (cw,ch,S.fromList [Coord a c | a<-[x0..x1], c<-[0..ch-1]])
  HUnion l r->do (wl,hl,pl)<-evalShapeF1 env b l; (wr,hr,pr)<-evalShapeF1 env b r; same (wl,hl) (wr,hr); Right (wl,hl,S.union pl pr)
  HDiff l r->do (wl,hl,pl)<-evalShapeF1 env b l; (wr,hr,pr)<-evalShapeF1 env b r; same (wl,hl) (wr,hr); Right (wl,hl,S.difference pl pr)
  HMul l r->do
    (wl,hl,pl)<-evalShapeF1 env b l; (wr,hr,pr)<-evalShapeF1 env b r
    if wl*wr>30 || hl*hr>30 then Left (LayoutError ("Mul frame "++show (wl*wr,hl*hr)++" exceeds 30")) else Right ()
    Right (wl*wr,hl*hr,S.fromList [Coord (i*wr+u) (j*hr+v) | Coord i j<-S.toList pl, Coord u v<-S.toList pr])
  HTransform d a->d4ApplySet d <$> evalShapeF1 env b a
  HTranslate i j a->do
    dx<-evalIntF1 env b i; dy<-evalIntF1 env b j
    (w,h,cells)<-evalShapeF1 env b a
    let moved=S.map (\(Coord x y)->Coord (x+dx) (y+dy)) cells
    if any (\(Coord x y)->x<0 || y<0 || x>=w || y>=h) (S.toList moved) then Left (LayoutError ("TranslateOutsideFrame: shift "++show (dx,dy)++" leaves the frame "++show (w,h))) else Right (w,h,moved)
  HConcat ax l r->do
    (wl,hl,pl)<-evalShapeF1 env b l; (wr,hr,pr)<-evalShapeF1 env b r
    case ax of
      AX->do
        if hl/=hr then Left (LayoutError ("FrameMismatch: Concat x needs equal heights, got "++show (hl,hr))) else Right ()
        if wl+wr>30 then Left (LayoutError ("Concat frame "++show (wl+wr,hl)++" exceeds 30")) else Right ()
        Right (wl+wr,hl,S.union pl (S.map (\(Coord x y)->Coord (x+wl) y) pr))
      AY->do
        if wl/=wr then Left (LayoutError ("FrameMismatch: Concat y needs equal widths, got "++show (wl,wr))) else Right ()
        if hl+hr>30 then Left (LayoutError ("Concat frame "++show (wl,hl+hr)++" exceeds 30")) else Right ()
        Right (wl,hl+hr,S.union pl (S.map (\(Coord x y)->Coord x (y+hl)) pr))
  HIntersect l r->do (wl,hl,pl)<-evalShapeF1 env b l; (wr,hr,pr)<-evalShapeF1 env b r; same (wl,hl) (wr,hr); Right (wl,hl,S.intersection pl pr)
  where
    g=feGrid env
    Dimensions cw ch=dimensions g
    same a c=if a==c then Right () else Left (LayoutError ("FrameMismatch: "++show a++" vs "++show c))

-- One coordinate (x when ax == AX) for a shape of frame extent `ext`.
evalCoord :: F1Env -> Maybe Binding -> Axis -> Int -> CoordE -> Either ConstructError Int
evalCoord env b ax ext c=case c of
  COrigin->Right 0
  CKeep o->do (_,x)<-evalObjF1 env b o; Right (objMin ax x)
  CMaxPt o->do (_,x)<-evalObjF1 env b o; Right (objMax ax x)
  CAfter o->do (_,x)<-evalObjF1 env b o; Right (objMax ax x+1)
  CBefore o->do (_,x)<-evalObjF1 env b o; Right (objMin ax x-ext)
  CCentre o->do
    (_,x)<-evalObjF1 env b o
    let e=objMax ax x-objMin ax x+1
    if odd e then Right (objMin ax x+(e-1) `div` 2) else Left (LayoutError ("Centre: extent "++show e++" has no unique integer centre axis"))

-- ---------------------------------------------------------------- execution

data F1Exec = F1Exec { f1Bindings :: [(Maybe ObjectRef,Int,(Int,Int),Int)]   -- binding ref, colour, position, painted cells
                     , f1Canvas :: Dimensions, f1Painted :: M.Map Coord Int, f1Grid :: Grid } deriving (Eq,Show)

runF1Program :: F1Program -> Grid -> Either String Grid
runF1Program p g=either (Left . errorText) (Right . f1Grid) (runF1 p g)

runF1 :: F1Program -> Grid -> Either ConstructError F1Exec
runF1 p g=runF1Env (f1Env Nothing g) p

runF1Env :: F1Env -> F1Program -> Either ConstructError F1Exec
runF1Env env p=runF1SceneEnv env (sceneOfProgram p)

runF1SceneProgram :: F1Scene -> Grid -> Either String Grid
runF1SceneProgram sc g=either (Left . errorText) (Right . f1Grid) (runF1Scene sc g)

runF1Scene :: F1Scene -> Grid -> Either ConstructError F1Exec
runF1Scene sc g=runF1SceneEnv (f1Env Nothing g) sc

-- One interpreter for one or several layers.  Every binding of every layer paints
-- independently on the shared canvas; a cell painted twice with different colours
-- is a RenderError whether the two paints come from one layer or from two.
runF1SceneEnv :: F1Env -> F1Scene -> Either ConstructError F1Exec
runF1SceneEnv env (F1Scene canvasE baseE layers)=do
  perLayer<-mapM layerPaints (zip [0::Int ..] layers)
  let paints=concat perLayer
  dims<-case canvasE of
    FAsInput->Right (dimensions g)
    FLayerFrame->case nub [(w,h) | (_,_,_,_,(w,h),_)<-paints] of
      [(w,h)] | all (\(_,_,_,pos,_,_)->pos==(0,0)) paints -> Right (Dimensions w h)
              | otherwise -> Left (LayoutError "LayerFrame canvas needs the origin position")
      _->Left (LayoutError "LayerFrame: the bindings paint frames of different sizes")
  let Dimensions w h=dims
  if w<1 || h<1 || w>30 || h>30 then Left (RenderError ("canvas "++show (w,h)++" outside 1..30")) else Right ()
  painted<-foldl' (\acc (li,_,c,_,_,cells)->acc >>= \m->foldl' (\am p->am >>= \m'->paintCell li m' p c) (Right m) (S.toList cells)) (Right M.empty) paints
  if any (\(Coord x y)->x<0 || y<0 || x>=w || y>=h) (M.keys painted) then Left (LayoutError ("OutsideCanvas: painted cells exceed the canvas "++show (w,h))) else Right ()
  baseCell<-case baseE of
    BKeepInput->if dims==dimensions g then Right (\p->maybe 0 id (cell g p)) else Left (LayoutError "KeepInput needs the input canvas")
    BBlank c->do k<-evalColF1 env Nothing c; Right (const k)
  out<-either (Left . RenderError) Right (mkGrid [[maybe (baseCell (Coord x y)) fst (M.lookup (Coord x y) painted) | x<-[0..w-1]] | y<-[0..h-1]])
  Right (F1Exec [(r,c,pos,S.size cells) | (_,r,c,pos,_,cells)<-paints] dims (M.map fst painted) out)
  where
    g=feGrid env
    layerPaints (li,F1Layer scopeE shapeE colE (cxE,cyE))=do
      binds<-case scopeE of
        Once->Right [Nothing]
        With o->do (v,x)<-evalObjF1 env Nothing o; Right [Just (Binding v x)]
        MapEach st->do (v,_,os)<-evalSetF1 env st; if null os then Left (SelectionError "MapEach over an empty set") else Right [Just (Binding v o) | o<-os]
      mapM (one li shapeE colE cxE cyE) binds
    one li shapeE colE cxE cyE b=do
      (fw,fh,cells)<-evalShapeF1 env b shapeE
      c<-evalColF1 env b colE
      if c<0 || c>9 then Left (RenderError ("colour "++show c)) else Right ()
      x<-evalCoord env b AX fw cxE
      y<-evalCoord env b AY fh cyE
      Right (li,fmap (soRef . bObj) b,c,(x,y),(fw,fh),S.map (\(Coord a d)->Coord (a+x) (d+y)) cells)
    paintCell li m p c=case M.lookup p m of
      Just (c',li') | c'/=c -> Left (RenderError (if li'==li
                         then "two bindings paint "++show (cx p,cy p)++" with colours "++show (c',c)++" (a set has no order)"
                         else "two layers paint "++show (cx p,cy p)++" with colours "++show (c',c)++" (layers are unordered: a conflicting overlap is not expressible)"))
      Just _->Right m
      Nothing->Right (M.insert p (c,li) m)

-- ---------------------------------------------------------------- cost (shared definitions)

data T = T String [T] deriving (Eq,Ord)

treeOf :: F1Program -> T
treeOf (F1Program cv bs sc sh col (px,py))=T "Scene" [T (show cv) [],tBase bs,tScope sc,tShape sh,tCol col,T "Pos" [tCoord px,tCoord py]]

-- The layers are appended to the Scene node (no wrapper node), so a one-layer scene
-- has exactly the tree and the cost of its F1Program, and every further layer pays
-- for its own scope / shape / colour / position with sub-terms shared across layers.
treeOfScene :: F1Scene -> T
treeOfScene (F1Scene cv bs ls)=T "Scene" ([T (show cv) [],tBase bs]++concat [[tScope sc,tShape sh,tCol col,T "Pos" [tCoord px,tCoord py]] | F1Layer sc sh col (px,py)<-ls])
f1SceneCost :: F1Scene -> Int
f1SceneCost=sharedCostT . treeOfScene
f1SceneTreeCost :: F1Scene -> Int
f1SceneTreeCost=sizeT . treeOfScene

tBase :: BaseE -> T
tBase b=case b of BKeepInput->T "KeepInput" []; BBlank c->T "Blank" [tCol c]
tScope :: ScopeE -> T
tScope s=case s of Once->T "Once" []; With o->T "With" [tObj o]; MapEach st->T "MapEach" [tSet st]
tSet :: SetE -> T
tSet s=case s of SObjects v->T ("Objects@"++f1ViewShort v) []; SFilter p st->T "Filter" [tPred p,tSet st]
tPred :: Pred -> T
tPred p=case p of PAnd a b->T "And" [tPred a,tPred b]; _->T (predText p) []
tObj :: ObjE -> T
tObj o=case o of OVar->T "Var" []; OUnique k st->T ("Unique"++show k) [tSet st]; ORelated role anchor->T ("Related"++show role) [tObj anchor]
tInt :: IntE -> T
tInt i=case i of ILit n->T ("Lit"++show n) []; ICount st->T "Count" [tSet st]; INumColours st->T "NumColours" [tSet st]; IWidth o->T "Width" [tObj o]; IHeight o->T "Height" [tObj o]; INeg j->T "Neg" [tInt j]
tCol :: ColE -> T
tCol c=case c of CLitF k->T ("Colour"++show k) []; CColourOf o->T "ColourOf" [tObj o]; CViewBg v->T ("ViewBg@"++f1ViewShort v) []
-- a part carries its literal fields (axis, n, i) like a literal anchor: one node
tPart :: PartE -> T
tPart (Part ax n i)=T ("Part"++axisText ax++show n++"."++show i) []
tShape :: ShapeE -> T
tShape s=case s of
  HObj o->T "ObjMask" [tObj o]; HInCanvas o->T "InCanvas" [tObj o]; HSet st->T "SetMask" [tSet st]; HPart st p->T "PartMask" [tSet st,tPart p]
  HNode k o ip->T ("Node"++nodeKText k++case ip of Interp{}->show (niMul ip,niOnDemand ip); _->"") [case ip of ExplicitInterp _ _ policy->T ("Explain"++show policy++show (niMul ip)) [tObj o]; _->tObj o]
  HRect a b->T "Rect" [tInt a,tInt b]; HDiag a d->T ("Diag"++show d) [tInt a]; HFrame a->T "FrameOf" [tShape a]
  HRowBand o->T "RowBand" [tObj o]; HColBand o->T "ColBand" [tObj o]
  HUnion a b->T "Union" [tShape a,tShape b]; HDiff a b->T "Diff" [tShape a,tShape b]; HMul a b->T "Mul" [tShape a,tShape b]
  -- the group element / axis is a literal field of the node (like a Part's fields): one node
  HTransform d a->T ("Transform"++d4Text d) [tShape a]; HTranslate i j a->T "Translate" [tInt i,tInt j,tShape a]
  HConcat ax a b->T ("Concat"++axisText ax) [tShape a,tShape b]; HIntersect a b->T "Intersect" [tShape a,tShape b]
tCoord :: CoordE -> T
tCoord c=case c of COrigin->T "Origin" []; CKeep o->T "Keep" [tObj o]; CCentre o->T "Centre" [tObj o]; CAfter o->T "After" [tObj o]; CBefore o->T "Before" [tObj o]; CMaxPt o->T "MaxPt" [tObj o]

sharedCostT :: T -> Int
sharedCostT t0=fst (go S.empty t0)
  where
    go seen t@(T _ cs)
      | not (null cs) && S.member t seen = (1,seen)
      | otherwise = let (n,seen')=foldl' (\(acc,sn) c->let (k,sn')=go sn c in (acc+k,sn')) (0,seen) cs in (1+n,S.insert t seen')
sizeT :: T -> Int
sizeT (T _ cs)=1+sum (map sizeT cs)

-- shared cost of a shape expression alone (the bank's tier key)
shapeSharedCost :: ShapeE -> Int
shapeSharedCost=sharedCostT . tShape
-- tree cost of everything except the shape (the skeleton's queue cost)
skeletonTreeCost :: F1Program -> Int
skeletonTreeCost p=sizeT (treeOf p)-sizeT (tShape (fpShape p))

-- unit cost per node; a repeated sub-term (size > 1) costs one reference after its first occurrence
f1Cost :: F1Program -> Int
f1Cost=sharedCostT . treeOf

-- sharedCostT t = 1 + sum (arity n) over distinct non-leaf subterms n.
-- All nodes counted here have constructor tags that cannot occur in a ShapeE.
-- They must therefore be paid IN ADDITION to the standalone shape cost,
-- even when selectors, objects and integers are shared across the boundary.
-- The argument tier includes the nonnegative interpretation penalty.
completionLowerBound :: F1Program -> Int -> Int
completionLowerBound p tier=tier+sum [length cs | T tag cs<-S.toList (nodes (treeOf p)), tag `elem` exclusive]
  where
    nodes t@(T _ cs)=S.insert t (S.unions (map nodes cs))
    exclusive=["Scene","Pos","Blank","With","MapEach","ColourOf","Keep","Centre","After","Before","MaxPt"]
-- the plain tree cost (every reference counted in full), reported next to the shared cost
f1TreeCost :: F1Program -> Int
f1TreeCost=sizeT . treeOf

-- ---------------------------------------------------------------- geometry normal forms
--
-- Exact identities of the geometry operators (they hold on EVERY input, so
-- removing the non-normal side is not an observational merge):
--   Transform Id a                         = a
--   Transform d (Transform e a)            = Transform (d . e) a
--   Transform d (FrameOf a)                = FrameOf (Transform d a)
--   Transform d (Rect w h)                 = Rect w h | Rect h w
--   Transform d (Diag n dir)               = Diag n dir | Diag n (other dir)
--   op (Transform d a) (Transform d b)     = Transform d (op a b)     op in Union, Diff, Intersect, Mul
--   Intersect a a = a ;  Intersect a b = Intersect b a
--   Concat ax (Concat ax a b) c            = Concat ax a (Concat ax b c)
-- In every rule the normal side costs at most as much as the other one under
-- the shared unit cost, so restricting a generator to normal forms cannot
-- remove a cheaper program.  Translate has no sum operator in IntE, hence
-- nested translations are not rewritten (the generator simply does not nest them).

shapeUsesGeometry :: ShapeE -> Bool
shapeUsesGeometry s=case s of
  HTransform{}->True; HTranslate{}->True; HConcat{}->True; HIntersect{}->True
  HFrame a->shapeUsesGeometry a; HUnion a b->shapeUsesGeometry a || shapeUsesGeometry b
  HDiff a b->shapeUsesGeometry a || shapeUsesGeometry b; HMul a b->shapeUsesGeometry a || shapeUsesGeometry b
  _->False

-- Is the ROOT of the expression in normal form, assuming its children are?
shapeNormalTop :: ShapeE -> Bool
shapeNormalTop s=case s of
  HTransform DId _->False
  HTransform _ (HTransform _ _)->False
  HTransform _ (HFrame _)->False
  HTransform _ (HRect _ _)->False
  HTransform _ (HDiag _ _)->False
  HUnion (HTransform d _) (HTransform e _)->d/=e
  HDiff (HTransform d _) (HTransform e _)->d/=e
  HMul (HTransform d _) (HTransform e _)->d/=e
  HIntersect (HTransform d _) (HTransform e _) | d==e->False
  HIntersect a b->a<b
  HConcat ax (HConcat ax' _ _) _->ax/=ax'
  HTranslate (ILit 0) (ILit 0) _->False
  HTranslate _ _ (HTranslate _ _ _)->False
  _->True

-- Rewrite to the normal form (bottom-up; denotation preserving).
normalizeShape :: ShapeE -> ShapeE
normalizeShape s=case s of
  HFrame a->HFrame (normalizeShape a)
  HUnion a b->pull HUnion (normalizeShape a) (normalizeShape b)
  HDiff a b->pull HDiff (normalizeShape a) (normalizeShape b)
  HMul a b->pull HMul (normalizeShape a) (normalizeShape b)
  HIntersect a b->
    let a'=normalizeShape a; b'=normalizeShape b
    in if a'==b' then a' else pull HIntersect (min a' b') (max a' b')
  HConcat ax a b->case normalizeShape a of
    HConcat ax' x y | ax'==ax->normalizeShape (HConcat ax x (HConcat ax y b))
    a'->HConcat ax a' (normalizeShape b)
  HTranslate i j a->case (i,j) of
    (ILit 0,ILit 0)->normalizeShape a
    _->HTranslate i j (normalizeShape a)
  HTransform d a->transform d (normalizeShape a)
  _->s
  where
    pull op a b=case (a,b) of
      (HTransform d x,HTransform e y) | d==e->transform d (normalizeShape (op x y))
      _->op a b
    transform d a=case (d,a) of
      (DId,_)->a
      (_,HTransform e x)->transform (d4Compose d e) x
      (_,HFrame x)->HFrame (transform d x)
      (_,HRect w h)->if d4Swaps d then HRect h w else HRect w h
      (_,HDiag n dir)->HDiag n (if d `elem` [DFlipX,DFlipY,DRot90,DRot270] then other dir else dir)
      _->HTransform d a
    other dir=case dir of DownRight->DownLeft; DownLeft->DownRight

-- ---------------------------------------------------------------- text / JSON

setTextF1 :: SetE -> String
setTextF1 (SObjects v)="Objects@"++f1ViewShort v
setTextF1 (SFilter p s)="Filter("++predText p++", "++setTextF1 s++")"
objTextF1 :: ObjE -> String
objTextF1 OVar="x"
objTextF1 (ORelated role anchor)=show role++"("++objTextF1 anchor++")"
objTextF1 (OUnique k s)="Unique["++(case k of 0->"TheOnly"; 1->"LargestArea"; _->"SmallestArea")++"]("++setTextF1 s++")"
intTextF1 :: IntE -> String
intTextF1 i=case i of ILit n->show n; ICount s->"Count("++setTextF1 s++")"; INumColours s->"NumColours("++setTextF1 s++")"; IWidth o->"Width("++objTextF1 o++")"; IHeight o->"Height("++objTextF1 o++")"; INeg j->"Neg("++intTextF1 j++")"
colTextF1 :: ColE -> String
colTextF1 c=case c of CLitF k->show k; CColourOf o->"ColourOf("++objTextF1 o++")"; CViewBg v->"ViewBg@"++f1ViewShort v
shapeTextF1 :: ShapeE -> String
shapeTextF1 s=case s of
  HObj o->"ObjMask("++objTextF1 o++")"; HInCanvas o->"InCanvas("++objTextF1 o++")"; HSet st->"SetMask("++setTextF1 st++")"
  HPart st (Part ax n i)->"PartMask("++setTextF1 st++", "++axisText ax++" "++show i++"/"++show n++")"
  HNode k o ip->nodeKText k++"("++objTextF1 o++(case ip of ExplicitInterp _ _ policy->", "++show policy; _->"")++(if niOnDemand ip then ", on-demand" else "")++(if niMul ip then "" else ", no-Mul")++")"
  HRect a b->"Rect("++intTextF1 a++", "++intTextF1 b++")"; HDiag a d->"Diag("++intTextF1 a++", "++show d++")"; HFrame a->"FrameOf("++shapeTextF1 a++")"
  HRowBand o->"RowBand("++objTextF1 o++")"; HColBand o->"ColBand("++objTextF1 o++")"
  HUnion a b->"Union("++shapeTextF1 a++", "++shapeTextF1 b++")"; HDiff a b->"Diff("++shapeTextF1 a++", "++shapeTextF1 b++")"; HMul a b->"Mul("++shapeTextF1 a++", "++shapeTextF1 b++")"
  HTransform d a->d4Text d++"("++shapeTextF1 a++")"; HTranslate i j a->"Translate(("++intTextF1 i++", "++intTextF1 j++"), "++shapeTextF1 a++")"
  HConcat ax a b->"Concat"++(if ax==AX then "X" else "Y")++"("++shapeTextF1 a++", "++shapeTextF1 b++")"; HIntersect a b->"Intersect("++shapeTextF1 a++", "++shapeTextF1 b++")"
coordTextF1 :: CoordE -> String
coordTextF1 c=case c of COrigin->"0"; CKeep o->"Keep("++objTextF1 o++")"; CMaxPt o->"MaxPt("++objTextF1 o++")"; CCentre o->"Centre("++objTextF1 o++")"; CAfter o->"After("++objTextF1 o++")"; CBefore o->"Before("++objTextF1 o++")"

f1Text :: F1Program -> String
f1Text (F1Program cv b sc sh col (px,py))="Scene(canvas="++(case cv of FAsInput->"AsInput"; FLayerFrame->"LayerFrame")++", base="++(case b of BKeepInput->"KeepInput"; BBlank c->"Blank("++colTextF1 c++")")
  ++", "++(case sc of Once->"Once"; With o->"With x = "++objTextF1 o; MapEach st->"MapEach x in "++setTextF1 st)++": Paint("++shapeTextF1 sh++", colour="++colTextF1 col++", at=("++coordTextF1 px++", "++coordTextF1 py++")))"

layerTextF1 :: F1Layer -> String
layerTextF1 (F1Layer sc sh col (px,py))=(case sc of Once->"Once"; With o->"With x = "++objTextF1 o; MapEach st->"MapEach x in "++setTextF1 st)++": Paint("++shapeTextF1 sh++", colour="++colTextF1 col++", at=("++coordTextF1 px++", "++coordTextF1 py++"))"
-- a one-layer scene prints exactly as its F1Program
f1SceneText :: F1Scene -> String
f1SceneText (F1Scene cv b ls)="Scene(canvas="++(case cv of FAsInput->"AsInput"; FLayerFrame->"LayerFrame")++", base="++(case b of BKeepInput->"KeepInput"; BBlank c->"Blank("++colTextF1 c++")")
  ++", "++(case ls of [l]->layerTextF1 l; _->"layers=["++intercalateL "; " (map layerTextF1 ls)++"]")++")"
  where intercalateL sep xs=case xs of []->""; [x]->x; (x:rest)->x++sep++intercalateL sep rest

viewJ :: F1View -> String
viewJ (F1View v c)=jobj [("view",jstr (viewText v)),("connectivity",jstr (show c))]
setJ :: SetE -> String
setJ (SObjects v)=jobj [("kind",jstr "Objects"),("view",viewJ v)]
setJ (SFilter p s)=jobj [("kind",jstr "Filter"),("predicate",predJSON p),("set",setJ s)]
objJ :: ObjE -> String
objJ OVar=jobj [("kind",jstr "Var")]
objJ (ORelated role anchor)=jobj [("kind",jstr "Related"),("role",jstr (show role)),("anchor",objJ anchor),("cardinality",jstr "Unique"),("frame",jstr "SelectedObjectBBox")]
objJ (OUnique k s)=jobj [("kind",jstr "Unique"),("selector",jstr (case k of 0->"TheOnly"; 1->"LargestArea"; _->"SmallestArea")),("set",setJ s)]
intJ :: IntE -> String
intJ i=case i of
  ILit n->jobj [("kind",jstr "Lit"),("value",show n)]; ICount s->jobj [("kind",jstr "Count"),("set",setJ s)]; INumColours s->jobj [("kind",jstr "NumColours"),("set",setJ s)]
  IWidth o->jobj [("kind",jstr "Width"),("object",objJ o)]; IHeight o->jobj [("kind",jstr "Height"),("object",objJ o)]
  INeg j->jobj [("kind",jstr "Neg"),("value",intJ j)]
colJ :: ColE -> String
colJ c=case c of CLitF k->jobj [("kind",jstr "Lit"),("value",show k)]; CColourOf o->jobj [("kind",jstr "ColourOf"),("object",objJ o)]; CViewBg v->jobj [("kind",jstr "ViewBg"),("view",viewJ v)]
shapeJ :: ShapeE -> String
shapeJ s=case s of
  HObj o->jobj [("op",jstr "ObjMask"),("object",objJ o)]; HInCanvas o->jobj [("op",jstr "InCanvas"),("object",objJ o)]; HSet st->jobj [("op",jstr "SetMask"),("set",setJ st)]
  HPart st (Part ax n i)->jobj [("op",jstr "PartMask"),("set",setJ st),("axis",jstr (axisText ax)),("parts",show n),("index",show i)]
  HNode k o ip->jobj ([("op",jstr "Node"),("node",jstr (nodeKText k)),("object",objJ o),("mul_forms",if niMul ip then "true" else "false"),("on_demand",if niOnDemand ip then "true" else "false")]++case ip of ExplicitInterp _ _ policy->[("interpretation_policy",jstr (show policy))]; _->[])
  HRect a b->jobj [("op",jstr "Rect"),("w",intJ a),("h",intJ b)]; HDiag a d->jobj [("op",jstr "Diag"),("n",intJ a),("dir",jstr (show d))]
  HFrame a->jobj [("op",jstr "FrameOf"),("shape",shapeJ a)]; HRowBand o->jobj [("op",jstr "RowBand"),("object",objJ o)]; HColBand o->jobj [("op",jstr "ColBand"),("object",objJ o)]
  HUnion a b->jobj [("op",jstr "Union"),("left",shapeJ a),("right",shapeJ b)]; HDiff a b->jobj [("op",jstr "Diff"),("left",shapeJ a),("right",shapeJ b)]; HMul a b->jobj [("op",jstr "Mul"),("left",shapeJ a),("right",shapeJ b)]
  HTransform d a->jobj [("op",jstr "Transform"),("element",jstr (d4Text d)),("shape",shapeJ a)]
  HTranslate i j a->jobj [("op",jstr "Translate"),("dx",intJ i),("dy",intJ j),("shape",shapeJ a)]
  HConcat ax a b->jobj [("op",jstr "Concat"),("axis",jstr (axisText ax)),("left",shapeJ a),("right",shapeJ b)]
  HIntersect a b->jobj [("op",jstr "Intersect"),("left",shapeJ a),("right",shapeJ b)]
coordJ :: CoordE -> String
coordJ c=case c of COrigin->jobj [("kind",jstr "Origin")]; CKeep o->jobj [("kind",jstr "Keep"),("object",objJ o)]; CMaxPt o->jobj [("kind",jstr "MaxPt"),("object",objJ o)]; CCentre o->jobj [("kind",jstr "Centre"),("object",objJ o)]; CAfter o->jobj [("kind",jstr "After"),("object",objJ o)]; CBefore o->jobj [("kind",jstr "Before"),("object",objJ o)]

f1JSON :: F1Program -> String
f1JSON p@(F1Program cv b sc sh col (px,py))=jobj
  [("language",jstr f1LangVersion),("canvas",jstr (case cv of FAsInput->"AsInput"; FLayerFrame->"LayerFrame")),("base",case b of BKeepInput->jobj [("kind",jstr "KeepInput")]; BBlank c->jobj [("kind",jstr "Blank"),("colour",colJ c)])
  ,("scope",case sc of Once->jobj [("kind",jstr "Once")]; With o->jobj [("kind",jstr "With"),("object",objJ o)]; MapEach st->jobj [("kind",jstr "MapEach"),("set",setJ st)])
  ,("shape",shapeJ sh),("colour",colJ col),("position",jarr [coordJ px,coordJ py]),("cost_shared",show (f1Cost p)),("cost_tree",show (f1TreeCost p))]

f1SceneJSON :: F1Scene -> String
f1SceneJSON sc@(F1Scene cv b ls)=jobj
  [("language",jstr f1LangVersion),("canvas",jstr (case cv of FAsInput->"AsInput"; FLayerFrame->"LayerFrame")),("base",case b of BKeepInput->jobj [("kind",jstr "KeepInput")]; BBlank c->jobj [("kind",jstr "Blank"),("colour",colJ c)])
  ,("layers",jarr [jobj [("scope",case scope of Once->jobj [("kind",jstr "Once")]; With o->jobj [("kind",jstr "With"),("object",objJ o)]; MapEach st->jobj [("kind",jstr "MapEach"),("set",setJ st)])
                        ,("shape",shapeJ sh),("colour",colJ col),("position",jarr [coordJ px,coordJ py])] | F1Layer scope sh col (px,py)<-ls])
  ,("layer_semantics",jstr "unordered; conflicting overlap is a RenderError")
  ,("cost_shared",show (f1SceneCost sc)),("cost_tree",show (f1SceneTreeCost sc))]
