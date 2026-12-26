-- LATIS Stage F1 (geometry extension): the dihedral group D4 acting on framed
-- shapes.  A shape lives in a frame (w, h) with cells (x, y), 0 <= x < w,
-- 0 <= y < h.  Every element maps a frame to a frame and a cell to a cell:
--
--   DId             (x, y)            frame (w, h)
--   DFlipX          (w-1-x, y)        frame (w, h)     mirror left <-> right
--   DFlipY          (x, h-1-y)        frame (w, h)     mirror top <-> bottom
--   DRot180         (w-1-x, h-1-y)    frame (w, h)
--   DTranspose      (y, x)            frame (h, w)     main-diagonal reflection
--   DRot90          (h-1-y, x)        frame (h, w)     clockwise quarter turn
--   DRot270         (y, w-1-x)        frame (h, w)     counter-clockwise quarter turn
--   DAntiTranspose  (h-1-y, w-1-x)    frame (h, w)     anti-diagonal reflection
--
-- The group table is not typed in by hand: `d4Compose` and `d4Inverse` are
-- derived from the action on one asymmetric probe (so the algebra cannot
-- disagree with the semantics), and the unit tests check associativity,
-- inverses and the action law on random masks.
module Synthesis.Collection.Construct.D4
  ( D4(..), allD4, nonIdentityD4, d4Text, d4Swaps, d4Frame, d4Point, d4Compose, d4Inverse
  , d4ApplySet, d4ApplyPacked, d4InversePacked
  ) where

import Latent.Grid (Coord(..))
import qualified Data.IntSet as IS
import qualified Data.Set as S

data D4 = DId | DFlipX | DFlipY | DRot180 | DTranspose | DRot90 | DRot270 | DAntiTranspose
  deriving (Eq,Ord,Show,Enum,Bounded)

allD4 :: [D4]
allD4=[minBound..maxBound]
nonIdentityD4 :: [D4]
nonIdentityD4=filter (/=DId) allD4

d4Text :: D4 -> String
d4Text d=case d of
  DId->"Id"; DFlipX->"FlipX"; DFlipY->"FlipY"; DRot180->"Rot180"
  DTranspose->"Transpose"; DRot90->"Rot90"; DRot270->"Rot270"; DAntiTranspose->"AntiTranspose"

-- does the element exchange the two frame extents?
d4Swaps :: D4 -> Bool
d4Swaps d=d `elem` [DTranspose,DRot90,DRot270,DAntiTranspose]

-- the frame of the image of a (w, h) frame
d4Frame :: D4 -> (Int,Int) -> (Int,Int)
d4Frame d (w,h)=if d4Swaps d then (h,w) else (w,h)

-- the image of one cell of a (w, h) frame
d4Point :: D4 -> (Int,Int) -> (Int,Int) -> (Int,Int)
d4Point d (w,h) (x,y)=case d of
  DId->(x,y)
  DFlipX->(w-1-x,y)
  DFlipY->(x,h-1-y)
  DRot180->(w-1-x,h-1-y)
  DTranspose->(y,x)
  DRot90->(h-1-y,x)
  DRot270->(y,w-1-x)
  DAntiTranspose->(h-1-y,w-1-x)

d4ApplySet :: D4 -> (Int,Int,S.Set Coord) -> (Int,Int,S.Set Coord)
d4ApplySet d (w,h,cells)=
  let (w',h')=d4Frame d (w,h)
  in (w',h',S.map (\(Coord x y)->let (a,b)=d4Point d (w,h) (x,y) in Coord a b) cells)

-- packed cells: y*64+x (frames never exceed 30)
d4ApplyPacked :: D4 -> (Int,Int,IS.IntSet) -> (Int,Int,IS.IntSet)
d4ApplyPacked d (w,h,cells)=
  let (w',h')=d4Frame d (w,h)
  in (w',h',IS.fromList [b*64+a | k<-IS.toList cells, let (y,x)=k `divMod` 64, let (a,b)=d4Point d (w,h) (x,y)])

-- Pre-image under d of packed cells given in the RESULT frame (w, h): the cells q of the
-- operand frame with d q in the set.
d4InversePacked :: D4 -> (Int,Int) -> IS.IntSet -> IS.IntSet
d4InversePacked d (w,h) cells=let (_,_,r)=d4ApplyPacked (d4Inverse d) (w,h,cells) in r

-- An asymmetric probe: its eight images are pairwise different.
probe :: (Int,Int,S.Set Coord)
probe=(2,3,S.fromList [Coord 0 0,Coord 1 0,Coord 0 1])

-- (a `d4Compose` b) x = a (b x)
d4Compose :: D4 -> D4 -> D4
d4Compose a b=case [c | c<-allD4, d4ApplySet c probe==target] of
  c:_->c
  []->error "D4: composition left the group (impossible)"
  where target=d4ApplySet a (d4ApplySet b probe)

d4Inverse :: D4 -> D4
d4Inverse a=case [c | c<-allD4, d4Compose c a==DId] of
  c:_->c
  []->error "D4: element without inverse (impossible)"
