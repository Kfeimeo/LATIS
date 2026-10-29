-- LATIS Stage E5: everything an input-side expression may read, computed from
-- ONE input grid (shared by the typed binding grammar of Binding and the
-- one-layer Map constructions of MapConstruct). No output, no case index.
module Synthesis.Collection.Output.InputCtx
  ( InputCtx(..), ObjInfo(..), ViewInfo(..), ObjSel(..), inputCtx, viewInfo, selectObj, selText, shortView, legalViewsOf, commonColoursOf
  ) where

import Latent.Grid
import Synthesis.Collection.Geometry.View (ViewId(..), viewText, viewRegions, allBackgroundViews, ViewResult(..), Region(..))
import Synthesis.Collection.Geometry.Cover (PixelSet, boundsOfPixels, BoundsE(..), Rect(..))
import Synthesis.Collection.Region.Program (treeFor)
import Synthesis.Collection.Region.Partition (RegionTree, defaultPartitionBudget)
import qualified Data.Map.Strict as M
import qualified Data.Map as ML
import qualified Data.Set as S
import Data.List (sortOn, sort, group)

data ObjSel = OnlyObject | LargestObject | SmallestObject | ObjectOfColour Int deriving (Eq,Ord,Show)
data ObjInfo = ObjInfo { oiColour :: Int, oiX, oiY, oiW, oiH, oiArea :: Int, oiMask :: PixelSet } deriving (Eq,Show)
-- objects in reading order (top-left corner); the region tree is lazy (built only when a Region expression is evaluated)
data ViewInfo = ViewInfo { viObjects :: [ObjInfo], viBackground :: Maybe Int, viTree :: Either String RegionTree }
data InputCtx = InputCtx { icGrid :: Grid, icW, icH :: Int, icViews :: ML.Map ViewId (Either String ViewInfo), icColourFreq :: [(Int,Int)] }

inputCtx :: Grid -> InputCtx
inputCtx g=
  let Dimensions w h=dimensions g
      mk v=do
        vr<-viewRegions v g
        let objs=sortOn (\o->(oiY o,oiX o)) [ObjInfo (case M.elems (rgColors r) of (c:_)->c; []->0) (rx0 b) (ry0 b) (rx1 b-rx0 b+1) (ry1 b-ry0 b+1) (S.size (rgPixels r)) (rgPixels r) | r<-vrRegions vr, PixelBounds b<-[boundsOfPixels (rgPixels r)]]
        Right (ViewInfo objs (vrBackground vr) (treeFor defaultPartitionBudget v g))
      freq=sortOn (\(c,n)->(negate n,c)) [(head grp,length grp) | grp<-group (sort (concat (rows g)))]
  in InputCtx g w h (ML.fromList [(v,mk v) | v<-LegacyView:allBackgroundViews]) freq

viewInfo :: InputCtx -> ViewId -> Either String ViewInfo
viewInfo ctx v=maybe (Left ("view "++viewText v++" unavailable")) id (ML.lookup v (icViews ctx))

-- Unique object of a view or a structured failure (never a silent default).
selectObj :: ViewInfo -> ObjSel -> Either String ObjInfo
selectObj vi sel=
  let os=viObjects vi
      uniq what xs=case xs of [o]->Right o; []->Left (what++": no object"); _->Left (what++": not unique ("++show (length xs)++")")
      extremum what f=case sortOn f os of (a:b:_) | f a==f b->Left (what++": tie"); (a:_)->Right a; []->Left (what++": no object")
  in case sel of
       OnlyObject->uniq "OnlyObject" os
       LargestObject->extremum "LargestObject" (negate . oiArea)
       SmallestObject->extremum "SmallestObject" oiArea
       ObjectOfColour c->uniq ("ObjectOfColour "++show c) [o | o<-os, oiColour o==c]

selText :: ObjSel -> String
selText s=case s of OnlyObject->"OnlyObject"; LargestObject->"LargestObject"; SmallestObject->"SmallestObject"; ObjectOfColour c->"ObjectOfColour("++show c++")"
shortView :: ViewId -> String
shortView LegacyView="Legacy"
shortView (BackgroundView h)=show h

-- views legal on every training input / colours present in every training input
legalViewsOf :: [InputCtx] -> [ViewId]
legalViewsOf ctxs=[v | v<-LegacyView:allBackgroundViews, all (\c->either (const False) (const True) (viewInfo c v)) ctxs]
commonColoursOf :: [InputCtx] -> [Int]
commonColoursOf []=[]
commonColoursOf ctxs=sort (foldr1 (\a b->[c | c<-a, c `elem` b]) [map fst (icColourFreq c) | c<-ctxs])
