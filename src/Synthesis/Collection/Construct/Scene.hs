-- LATIS Stage F0: input scenes (one view of one grid) with opaque object refs.
--
-- Extraction reuses the existing view rules (Geometry.View.viewRegions:
-- single-colour 4-connected components of the non-background pixels under
-- one of the four background hypotheses).  The internal enumeration order of
-- the extractor is NOT a semantic fact: `extractSceneSeeded` relabels the
-- refs with a seed-derived permutation so that tests can check that no
-- program result depends on it.
module Synthesis.Collection.Construct.Scene
  ( extractScene, extractSceneSeeded, sceneObjInfo, legalViewsFor, viewsOfOutput, outputBags, OutputBag(..), sceneJSONF0, componentsOf
  ) where

import Latent.Grid
import Synthesis.Collection.Geometry.View (ViewId(..), viewText, viewRegions, allBackgroundViews, ViewResult(..), Region(..))
import Synthesis.Collection.Geometry.Cover (boundsOfPixels, BoundsE(..))
import Synthesis.Collection.Output.InputCtx (ObjInfo(..))
import Synthesis.Collection.Construct.Types
import Synthesis.Collection.Diagnostics (jstr, jobj, jarr, jmaybe)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Data.List (sortOn)

-- The scene of a view; Left when the view's background hypothesis is not applicable.
extractScene :: ViewId -> Grid -> Either ConstructError InputScene
extractScene=extractSceneSeeded Nothing

-- Same scene, refs relabelled by a seed permutation (Nothing = extractor order).
extractSceneSeeded :: Maybe Int -> ViewId -> Grid -> Either ConstructError InputScene
extractSceneSeeded seed v g=case viewRegions v g of
  Left e->Left (ViewError (viewText v++": "++e))
  Right vr->
    let objs=[SceneObj (ObjectRef i) (colourOf r) (rgPixels r) b | r<-vrRegions vr, PixelBounds b<-[boundsOfPixels (rgPixels r)], let i=rgId r]
        relabel=case seed of
          Nothing->objs
          Just s->let n=length objs; keys=take n (tail (iterate (\x->(x*1103515245+12345) `mod` 2147483648) (abs s+1)))
                      order=map snd (sortOn fst (zip keys [0..n-1]))
                  in [o {soRef=ObjectRef k} | (o,k)<-zip objs order]
    in Right (InputScene v (vrCanvas vr) (vrBackground vr) (M.fromList [(soRef o,o) | o<-relabel]))
  where colourOf r=case M.elems (rgColors r) of (c:_)->c; []->0

-- The record the E5 component constructors understand.
sceneObjInfo :: SceneObj -> ObjInfo
sceneObjInfo o=ObjInfo (soColour o) (objMin AX o) (objMin AY o) (objWidth o) (objHeight o) (objArea o) (soPixels o)

-- Views whose background hypothesis is applicable on EVERY given grid.
legalViewsFor :: [Grid] -> [ViewId]
legalViewsFor gs=[v | v<-LegacyView:allBackgroundViews, all (\g->either (const False) (const True) (extractScene v g)) gs]

viewsOfOutput :: Grid -> [ViewId]
viewsOfOutput g=legalViewsFor [g]

-- Appearance bags of one OUTPUT grid under every applicable view: induction
-- evidence only (ObservedAppearanceMatch); never part of a program.
data OutputBag = OutputBag { obView :: ViewId, obBag :: Bag, obBackground :: Maybe Int, obObjects :: [SceneObj] } deriving (Eq,Show)
outputBags :: Grid -> [OutputBag]
outputBags g=[OutputBag v (bagOf (sceneObjects sc)) (isBackground sc) (sceneObjects sc) | v<-LegacyView:allBackgroundViews, Right sc<-[extractScene v g]]

-- 4-connected components of a pixel set (used by the hollow predicates and tests).
componentsOf :: S.Set Coord -> [S.Set Coord]
componentsOf px=go px
  where
    go remaining=case S.minView remaining of
      Nothing->[]
      Just (p,_)->let comp=flood remaining S.empty [p] in comp:go (S.difference remaining comp)
    flood _ seen []=seen
    flood px' seen (p:queue)
      | S.member p seen || not (S.member p px') = flood px' seen queue
      | otherwise = flood px' (S.insert p seen) ([add p (Vec dx dy) | (dx,dy)<-[(1,0),(-1,0),(0,1),(0,-1)]]++queue)

sceneJSONF0 :: InputScene -> String
sceneJSONF0 sc=jobj [("view",jstr (viewText (isView sc))),("canvas",jarr [show (gridWidth (isCanvas sc)),show (gridHeight (isCanvas sc))]),("background",jmaybe show (isBackground sc))
  ,("objects",jarr [jobj [("ref",show (refIndex (soRef o))),("colour",show (soColour o)),("x",show (objMin AX o)),("y",show (objMin AY o)),("w",show (objWidth o)),("h",show (objHeight o)),("area",show (objArea o))] | o<-sceneObjects sc])
  ,("note",jstr "refs are runtime identities of this extraction; programs never mention them")]
