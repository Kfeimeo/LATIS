-- LATIS Stage F0: object predicates with executable semantics and the
-- PROVABLE part of their semantic partial order.
--
--   IsHollow o            the bounding box of o contains a 4-connected
--                         component of non-object cells that touches no side
--                         of the bounding box (hence it is enclosed by object
--                         pixels and not connected to the outside of the box).
--                         Several holes are allowed; colours play no role.
--   IsHollowRectangle o   the mask is exactly its bounding rectangle minus ONE
--                         non-empty rectangle strictly inside it (the frame of
--                         any thickness, uniform or not per side).
--   IsSolidRectangle o    the mask is exactly its bounding rectangle.
--   ColourIs c / ColourIsNot c, TouchesCanvasBorder / NotTouchesCanvasBorder,
--   PAll (true), PAnd p q.
--
-- Partial order  P1 <= P2  iff  forall scene, object: P1 o => P2 o.  Only
-- edges with a proof are produced (`refinementEdges`); every edge is also
-- checked by an exhaustive bounded model (`boundedModelCheck`) and the
-- Python verifier repeats that check independently.  Predicates with equal
-- training selections are NEVER merged here: equality of training
-- signatures is not an edge.
module Synthesis.Collection.Construct.Predicate
  ( Pred(..), evalPred, isHollowMask, isHollowRectangleMask, isSolidRectangleMask, holesOfMask
  , predCost, predText, predJSON, predAtoms, basePredicates
  , RefinementEdge(..), refinementEdges, boundedModelCheck, modelUniverse, edgeJSON
  ) where

import Latent.Grid
import Synthesis.Collection.Geometry.View (ViewId(..))
import Synthesis.Collection.Geometry.Cover (PixelSet, Rect(..), boundsOfPixels, BoundsE(..))
import Synthesis.Collection.Construct.Types
import Synthesis.Collection.Construct.Scene (componentsOf)
import Synthesis.Collection.Diagnostics (jstr, jobj, jarr, jbool)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Data.List (nub)

data Pred = PAll | IsHollow | IsHollowRectangle | IsSolidRectangle | ColourIs Int | ColourIsNot Int | TouchesCanvasBorder | NotTouchesCanvasBorder | PAnd Pred Pred
  deriving (Eq,Ord,Show)

-- ---------------------------------------------------------------- mask semantics (pure)

-- Components of (bbox \ mask) that touch no side of the bbox.
holesOfMask :: PixelSet -> [S.Set Coord]
holesOfMask px=case boundsOfPixels px of
  EmptyBounds->[]
  PixelBounds (Rect x0 y0 x1 y1)->
    let box=S.fromList [Coord x y | x<-[x0..x1], y<-[y0..y1]]
        empty=S.difference box px
        touches c=any (\(Coord x y)->x==x0 || x==x1 || y==y0 || y==y1) (S.toList c)
    in [c | c<-componentsOf empty, not (touches c)]

isHollowMask :: PixelSet -> Bool
isHollowMask=not . null . holesOfMask

isHollowRectangleMask :: PixelSet -> Bool
isHollowRectangleMask px=case boundsOfPixels px of
  EmptyBounds->False
  PixelBounds (Rect x0 y0 x1 y1)->
    let box=S.fromList [Coord x y | x<-[x0..x1], y<-[y0..y1]]
        empty=S.difference box px
    in not (S.null empty) && case boundsOfPixels empty of
         EmptyBounds->False
         PixelBounds (Rect a b c d)->a>x0 && b>y0 && c<x1 && d<y1 && S.size empty==(c-a+1)*(d-b+1)

isSolidRectangleMask :: PixelSet -> Bool
isSolidRectangleMask px=case boundsOfPixels px of
  EmptyBounds->False
  PixelBounds (Rect x0 y0 x1 y1)->S.size px==(x1-x0+1)*(y1-y0+1)

-- ---------------------------------------------------------------- evaluation

evalPred :: InputScene -> Pred -> SceneObj -> Bool
evalPred sc p o=case p of
  PAll->True
  IsHollow->isHollowMask (soPixels o)
  IsHollowRectangle->isHollowRectangleMask (soPixels o)
  IsSolidRectangle->isSolidRectangleMask (soPixels o)
  ColourIs c->soColour o==c
  ColourIsNot c->soColour o/=c
  TouchesCanvasBorder->touches
  NotTouchesCanvasBorder->not touches
  PAnd a b->evalPred sc a o && evalPred sc b o
  where
    Dimensions w h=isCanvas sc
    Rect x0 y0 x1 y1=soBounds o
    touches=x0==0 || y0==0 || x1==w-1 || y1==h-1

-- ---------------------------------------------------------------- cost / text / JSON

-- Frozen syntactic costs: PAll 0, structural unary 1 (IsHollow, IsSolidRectangle, border), IsHollowRectangle 2, colour literal 2, And 1 + operands.
predCost :: Pred -> Int
predCost p=case p of
  PAll->0; IsHollow->1; IsSolidRectangle->1; TouchesCanvasBorder->1; NotTouchesCanvasBorder->1; IsHollowRectangle->2; ColourIs _->2; ColourIsNot _->2
  PAnd a b->1+predCost a+predCost b
predText :: Pred -> String
predText p=case p of
  PAll->"All"; IsHollow->"IsHollow"; IsHollowRectangle->"IsHollowRectangle"; IsSolidRectangle->"IsSolidRectangle"; ColourIs c->"ColourIs "++show c; ColourIsNot c->"ColourIsNot "++show c
  TouchesCanvasBorder->"TouchesCanvasBorder"; NotTouchesCanvasBorder->"NotTouchesCanvasBorder"; PAnd a b->"And("++predText a++", "++predText b++")"
predJSON :: Pred -> String
predJSON p=case p of
  PAnd a b->jobj [("kind",jstr "And"),("left",predJSON a),("right",predJSON b)]
  ColourIs c->jobj [("kind",jstr "ColourIs"),("colour",show c)]
  ColourIsNot c->jobj [("kind",jstr "ColourIsNot"),("colour",show c)]
  _->jobj [("kind",jstr (predText p))]
predAtoms :: Pred -> [Pred]
predAtoms (PAnd a b)=predAtoms a++predAtoms b
predAtoms p=[p]

-- The finite base universe for a task: structural predicates plus the colour literals present in every training input.
basePredicates :: [Int] -> [Pred]
basePredicates colours=[PAll,IsHollow,IsHollowRectangle,IsSolidRectangle,TouchesCanvasBorder,NotTouchesCanvasBorder]++[ColourIs c | c<-colours]++[ColourIsNot c | c<-colours]

-- ---------------------------------------------------------------- provable refinement edges

-- P1 <= P2 (P1 more specific).  Proof names are rules of the definitions above.
data RefinementEdge = RefinementEdge { reSpecific :: Pred, reGeneral :: Pred, reProof :: String } deriving (Eq,Show)

refinementEdges :: [Pred] -> [RefinementEdge]
refinementEdges ps=nub (concat [edge a b | a<-ps, b<-ps, a/=b])
  where
    edge a b=[RefinementEdge a b why | Just why<-[implies a b]]
    -- direct, proof-carrying implications; no transitive closure is claimed beyond what `implies` derives itself
    implies a b
      | b==PAll = Just "top: every predicate implies All"
      | a==b = Nothing
      | PAnd l r<-a, l==b || r==b = Just "conjunction elimination: And(P,Q) => P and And(P,Q) => Q"
      | PAnd l r<-a, Just w<-implies l b = Just ("conjunction elimination then "++w)
      | PAnd l r<-a, Just w<-implies r b = Just ("conjunction elimination then "++w)
      | PAnd l r<-b, Just wl<-implies a l, Just wr<-implies a r = Just ("conjunction introduction: "++wl++" ; "++wr)
      | a==IsHollowRectangle && b==IsHollow = Just "the inner rectangle of a hollow rectangle is a component of bbox\\mask whose cells are strictly inside the bbox, hence an enclosed hole"
      | otherwise = Nothing

-- Exhaustive bounded model: every non-empty mask inside an n x n canvas as the
-- single object of a scene (colour 1 or 2, canvas n x n, so border predicates
-- and colour literals are exercised).  Returns the first counterexample.
modelUniverse :: Int -> [(InputScene,SceneObj)]
modelUniverse n=[ (InputScene LegacyView (Dimensions n n) (Just 0) (M.singleton (ObjectRef 0) o),o)
                | colour<-[1,2], bits<-[1..2^(n*n)-1 :: Int]
                , let px=S.fromList [Coord x y | k<-[0..n*n-1], odd (bits `div` (2^k)), let x=k `mod` n, let y=k `div` n]
                , PixelBounds b<-[boundsOfPixels px]
                , let o=SceneObj (ObjectRef 0) colour px b ]

boundedModelCheck :: Int -> RefinementEdge -> Maybe (InputScene,SceneObj)
boundedModelCheck n e=case [u | u@(sc,o)<-modelUniverse n, evalPred sc (reSpecific e) o, not (evalPred sc (reGeneral e) o)] of
  (u:_)->Just u
  []->Nothing

edgeJSON :: Int -> RefinementEdge -> String
edgeJSON n e=jobj [("specific",jstr (predText (reSpecific e))),("general",jstr (predText (reGeneral e))),("proof",jstr (reProof e))
  ,("bounded_model_check",jobj [("canvas",show n),("counterexample_found",jbool (boundedModelCheck n e/=Nothing))])]
