-- LATIS Stage F0: core types of the constructive Scene -> Scene language.
--
--   ObjectRef    an opaque reference to ONE object instance of ONE input scene.
--                Programs never contain an ObjectRef; the runtime creates them
--                when it extracts a view and the program only ever reaches an
--                object through Filter / SelectUnique / Map binders.  Two
--                objects with the same Appearance keep distinct refs (a Bag of
--                appearances, never a Set, is what group evidence compares).
--   SceneObj     colour + absolute PixelSet + bounds of one instance.
--   Appearance   colour + translation-normalised mask (Geometry.Cover.
--                pixelSetNormalize): position erased, local shape kept.
--   InputScene   one view of one input grid: canvas, view background (Nothing
--                for NoBackground) and the instances keyed by ObjectRef.
--   ConstructError  structured runtime failures (selection not unique, axis
--                ambiguous, order ambiguous, layout outside canvas, render
--                overlap, view unavailable, scope, NotImplemented); the
--                executor never falls back to a default on any of them.
module Synthesis.Collection.Construct.Types
  ( ObjectRef(..), refIndex, SceneObj(..), mkSceneObj, objArea, objWidth, objHeight, objRight, objBottom, objMin, objMax
  , Appearance(..), appearanceOf, Bag, bagOf, bagText, bagJSON, BagSummary, bagSummary, bagSummaryJSON, bagSize
  , InputScene(..), sceneObjects
  , ConstructError(..), errorKind, errorText
  , Axis(..), axisText, otherAxis
  ) where

import Latent.Grid
import Synthesis.Collection.Geometry.View (ViewId(..))
import Synthesis.Collection.Geometry.Cover (PixelSet, Rect(..), pixelSetNormalize)
import Synthesis.Collection.Construct.Mask (isHollowMask, isHollowRectangleMask, isSolidRectangleMask)
import Synthesis.Collection.Diagnostics (jstr, jobj, jarr)
import qualified Data.Map.Strict as M
import qualified Data.Set as S

newtype ObjectRef = ObjectRef Int deriving (Eq,Ord,Show)
refIndex :: ObjectRef -> Int
refIndex (ObjectRef i)=i

-- The three structural facts are lazy fields computed once per instance (every
-- candidate execution reads them instead of recomputing the hole components).
data SceneObj = SceneObj { soRef :: ObjectRef, soColour :: Int, soPixels :: PixelSet, soBounds :: Rect, soHollow :: Bool, soHollowRect :: Bool, soSolidRect :: Bool } deriving (Eq,Show)
mkSceneObj :: ObjectRef -> Int -> PixelSet -> Rect -> SceneObj
mkSceneObj r c px b=SceneObj r c px b (isHollowMask px) (isHollowRectangleMask px) (isSolidRectangleMask px)
objArea :: SceneObj -> Int
objArea=S.size . soPixels
objWidth, objHeight, objRight, objBottom :: SceneObj -> Int
objWidth o=rx1 (soBounds o)-rx0 (soBounds o)+1
objHeight o=ry1 (soBounds o)-ry0 (soBounds o)+1
objRight o=rx1 (soBounds o)
objBottom o=ry1 (soBounds o)
-- bounds along one axis (inclusive)
objMin, objMax :: Axis -> SceneObj -> Int
objMin AX o=rx0 (soBounds o)
objMin AY o=ry0 (soBounds o)
objMax AX o=rx1 (soBounds o)
objMax AY o=ry1 (soBounds o)

data Appearance = Appearance { apColour :: Int, apMask :: PixelSet } deriving (Eq,Ord,Show)
appearanceOf :: SceneObj -> Appearance
appearanceOf o=Appearance (soColour o) (pixelSetNormalize (soPixels o))
-- Multiset of appearances: duplicates are counted, never collapsed.
type Bag = M.Map Appearance Int
bagOf :: [SceneObj] -> Bag
bagOf os=M.fromListWith (+) [(appearanceOf o,1) | o<-os]
bagSize :: Bag -> Int
bagSize=sum . M.elems
bagText :: Bag -> String
bagText b=unwords [ "colour"++show (apColour a)++"x"++show (S.size (apMask a))++"px*"++show n | (a,n)<-M.toList b]
bagJSON :: Bag -> String
bagJSON b=jarr [jobj [("colour",show (apColour a)),("pixels",show (S.size (apMask a))),("mask",jarr [jarr [show x,show y] | Coord x y<-S.toList (apMask a)]),("multiplicity",show n)] | (a,n)<-M.toList b]
-- compact form (no mask cells): (colour, pixel count, bbox w, bbox h, multiplicity) per appearance
type BagSummary = [(Int,Int,Int,Int,Int)]
bagSummary :: Bag -> BagSummary
bagSummary b=[(apColour a,S.size (apMask a),1+maximum (0:[x | Coord x _<-S.toList (apMask a)]),1+maximum (0:[y | Coord _ y<-S.toList (apMask a)]),n) | (a,n)<-M.toList b]
bagSummaryJSON :: BagSummary -> String
bagSummaryJSON b=jarr [jobj [("colour",show c),("pixels",show px),("w",show w),("h",show h),("multiplicity",show n)] | (c,px,w,h,n)<-b]

data InputScene = InputScene { isView :: ViewId, isCanvas :: Dimensions, isBackground :: Maybe Int, isObjects :: M.Map ObjectRef SceneObj } deriving (Eq,Show)
sceneObjects :: InputScene -> [SceneObj]
sceneObjects=M.elems . isObjects

data ConstructError
  = ViewError String | SelectionError String | AxisError String | OrderError String | LayoutError String | RenderError String | ScopeError String | NotImplemented String
  deriving (Eq,Show)
errorKind :: ConstructError -> String
errorKind e=case e of
  ViewError _->"ViewError"; SelectionError _->"SelectionError"; AxisError _->"AxisError"; OrderError _->"OrderError"
  LayoutError _->"LayoutError"; RenderError _->"RenderError"; ScopeError _->"ScopeError"; NotImplemented _->"NotImplemented"
errorText :: ConstructError -> String
errorText e=errorKind e++": "++case e of
  ViewError s->s; SelectionError s->s; AxisError s->s; OrderError s->s; LayoutError s->s; RenderError s->s; ScopeError s->s; NotImplemented s->s

data Axis = AX | AY deriving (Eq,Ord,Show)
axisText :: Axis -> String
axisText AX="X"
axisText AY="Y"
otherAxis :: Axis -> Axis
otherAxis AX=AY
otherAxis AY=AX

_unused :: ()
_unused=let _=(jstr,LegacyView) in ()
