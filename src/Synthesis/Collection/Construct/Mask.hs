-- LATIS Stage F0: pure pixel-mask semantics shared by the object record (cached
-- lazily per instance) and the predicate evaluator.
module Synthesis.Collection.Construct.Mask (holesOfMask, isHollowMask, isHollowRectangleMask, isSolidRectangleMask, componentsOf) where

import Latent.Grid
import Synthesis.Collection.Geometry.Cover (PixelSet, Rect(..), boundsOfPixels, BoundsE(..))
import qualified Data.Set as S

-- 4-connected components of a pixel set.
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
