-- LATIS Stage F1: the fixed Shape algebra and its minimal-AST induction.
--
--   S ::= Rect | Diag | S `Union` S | S `Diff` S | S `Mul` S
--
--   Rect x y w h      the solid axis-aligned rectangle [x..x+w-1] x [y..y+h-1]
--   Diag x y n d      n >= 2 cells on one diagonal inside the n x n box at (x,y):
--                     DownRight (x+i,y+i), DownLeft (x+n-1-i,y+i); only offered
--                     when the object comes from an 8-connected (Mono8) view
--   Union a b         set union (overlap allowed)
--   Diff a b          set difference a \ b
--   Mul a b           non-commutative block replacement: every cell of a is
--                     replaced by one copy of b (b's frame = b's bounding box):
--                     cells {(ax0+(i-ax0)*wb+u, ay0+(j-ay0)*hb+v) | (i,j) in a, (u,v) in norm b}
--   Intersection is NOT an operator of the algebra: it is only observed on
--   the two leaf operands of an existing Union node (NOverlap).
--
-- Shape cost = number of primitive leaves (Rect/Diag); operators are free.
-- `induceMask` returns ALL ASTs of minimum leaf count inside a declared,
-- bounded universe of normal forms (exhaustive inside the universe, never a
-- claim about the whole algebra):
--   leaf          the mask is a solid rectangle (or a Diag under Mono8)
--   cover         union of k maximal rectangles / maximal diagonals (exact
--                 minimum set cover by iterative deepening, k <= max leaves)
--   diff          Diff (Rect bbox) X  with X = an induced AST of bbox \ mask
--   mul           Mul A B for every non-trivial Kronecker factorisation of the
--                 bounding box (all non-empty blocks equal B, B fills its box)
--   components    union of the induced ASTs of the 4-connected components
-- A mask whose minimum exceeds the leaf budget is AboveBudget; a search that
-- hit the work budget is BoundedBest (its cost is an upper bound only).
-- Non-minimal interpretations are never enumerated eagerly: `onDemandNode`
-- answers one bounded, constrained query when a complete program asks for a
-- node that no minimal AST provides.
module Synthesis.Collection.Construct.ShapeAlg
  ( Dir(..), SAST(..), evalAST, astLeaves, astText, astJSON, translateAST, astRootForm
  , InduceCfg(..), induceCfgDefault, Induction(..), induceStatusText, induceMask, inductionJSON
  , NodeK(..), nodeKText, NodeValue, resolveNode, onDemandNode, nodeOf
  , maximalRects, maximalDiags, normalizeMask, maskDims, mulFactorizations, shapeAlgVersion
  ) where

import Latent.Grid (Coord(..))
import Synthesis.Collection.Geometry.Cover (PixelSet)
import Synthesis.Collection.Diagnostics (jstr, jobj, jarr, jbool, jmaybe)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Data.Bits ((.&.), (.|.), shiftL, testBit)
import Data.List (sort, nub, foldl')

shapeAlgVersion :: String
shapeAlgVersion="F1-shape-v1: Rect|Diag(Mono8) leaves; Union(overlap), Diff, Mul(block replacement, frame=bbox of right factor); cost=leaves; universe=leaf|cover(maximal pieces)|diff(bbox)|mul(Kronecker)|components"

data Dir = DownRight | DownLeft deriving (Eq,Ord,Show)
data SAST = ARect !Int !Int !Int !Int | ADiag !Int !Int !Int !Dir | AUnion SAST SAST | ADiff SAST SAST | AMul SAST SAST deriving (Eq,Ord,Show)

-- ---------------------------------------------------------------- semantics

evalAST :: SAST -> PixelSet
evalAST a=case a of
  ARect x y w h->S.fromList [Coord (x+i) (y+j) | i<-[0..w-1], j<-[0..h-1]]
  ADiag x y n DownRight->S.fromList [Coord (x+i) (y+i) | i<-[0..n-1]]
  ADiag x y n DownLeft->S.fromList [Coord (x+n-1-i) (y+i) | i<-[0..n-1]]
  AUnion l r->S.union (evalAST l) (evalAST r)
  ADiff l r->S.difference (evalAST l) (evalAST r)
  AMul l r->
    let pa=evalAST l; pb=normalizeMask (evalAST r); (wb,hb)=maskDims pb
        (ax0,ay0)=minCorner pa
    in S.fromList [Coord (ax0+(i-ax0)*wb+u) (ay0+(j-ay0)*hb+v) | Coord i j<-S.toList pa, Coord u v<-S.toList pb]

astLeaves :: SAST -> Int
astLeaves a=case a of ARect{}->1; ADiag{}->1; AUnion l r->astLeaves l+astLeaves r; ADiff l r->astLeaves l+astLeaves r; AMul l r->astLeaves l+astLeaves r

astRootForm :: SAST -> String
astRootForm a=case a of ARect{}->"Rect"; ADiag{}->"Diag"; AUnion{}->"Union"; ADiff{}->"Diff"; AMul{}->"Mul"

-- Mul translates with its left factor (the right factor is used normalised).
translateAST :: Int -> Int -> SAST -> SAST
translateAST dx dy a=case a of
  ARect x y w h->ARect (x+dx) (y+dy) w h
  ADiag x y n d->ADiag (x+dx) (y+dy) n d
  AUnion l r->AUnion (translateAST dx dy l) (translateAST dx dy r)
  ADiff l r->ADiff (translateAST dx dy l) (translateAST dx dy r)
  AMul l r->AMul (translateAST dx dy l) r

astText :: SAST -> String
astText a=case a of
  ARect x y w h->"Rect("++show x++","++show y++","++show w++"x"++show h++")"
  ADiag x y n d->"Diag("++show x++","++show y++",n="++show n++","++show d++")"
  AUnion l r->"Union("++astText l++", "++astText r++")"
  ADiff l r->"Diff("++astText l++", "++astText r++")"
  AMul l r->"Mul("++astText l++", "++astText r++")"

astJSON :: SAST -> String
astJSON a=case a of
  ARect x y w h->jobj [("op",jstr "Rect"),("x",show x),("y",show y),("w",show w),("h",show h)]
  ADiag x y n d->jobj [("op",jstr "Diag"),("x",show x),("y",show y),("n",show n),("dir",jstr (show d))]
  AUnion l r->jobj [("op",jstr "Union"),("left",astJSON l),("right",astJSON r)]
  ADiff l r->jobj [("op",jstr "Diff"),("left",astJSON l),("right",astJSON r)]
  AMul l r->jobj [("op",jstr "Mul"),("left",astJSON l),("right",astJSON r)]

minCorner :: PixelSet -> (Int,Int)
minCorner px | S.null px = (0,0)
             | otherwise = let Coord x0 _=S.findMin px in (x0,S.foldl' (\a (Coord _ y)->min a y) maxBound px)

normalizeMask :: PixelSet -> PixelSet
normalizeMask px=let (x0,y0)=minCorner px in S.map (\(Coord x y)->Coord (x-x0) (y-y0)) px

-- bounding-box dimensions of a mask
maskDims :: PixelSet -> (Int,Int)
maskDims px | S.null px = (0,0)
            | otherwise = let Coord x0 _=S.findMin px; Coord x1 _=S.findMax px
                              (y0,y1)=S.foldl' (\(a,b) (Coord _ y)->(min a y,max b y)) (maxBound,minBound) px
                          in (x1-x0+1,y1-y0+1)

-- ---------------------------------------------------------------- pieces

rowBits :: PixelSet -> M.Map Int Integer
rowBits px=M.fromListWith (.|.) [(y,1 `shiftL` x) | Coord x y<-S.toList px]

runsOf :: Int -> Integer -> [(Int,Int)]
runsOf w b=go 0
  where
    go x | x>=w = []
         | testBit b x = let e=end x in (x,e):go (e+1)
         | otherwise = go (x+1)
    end x=if x+1<w && testBit b (x+1) then end (x+1) else x

-- Maximal rectangles of a normalised mask: for every row band the runs of the
-- AND of its rows are left/right maximal; a band is kept when it cannot grow up or down.
maximalRects :: PixelSet -> [SAST]
maximalRects px=
  let (w,h)=maskDims px; rb=rowBits px
      row y=M.findWithDefault 0 y rb
      bandMask r0 r1=(foldl' (.|.) 0 [1 `shiftL` x | x<-[r0..r1]]) :: Integer
      bands y0=takeWhile ((/=0) . snd) (tail (scanl (\(_,acc) y1->(y1,acc .&. row y1)) (y0-1,row y0) [y0..h-1]))
  in [ ARect x0 y0 (x1-x0+1) (y1-y0+1)
     | y0<-[0..h-1], (y1,acc)<-bands y0, (x0,x1)<-runsOf w acc
     , let m=bandMask x0 x1
     , not (y0>0 && row (y0-1) .&. m==m), not (y1<h-1 && row (y1+1) .&. m==m) ]

-- Maximal diagonal runs (length >= 2) in both directions.
maximalDiags :: PixelSet -> [SAST]
maximalDiags px=
  [ ADiag x y n DownRight | Coord x y<-S.toList px, not (S.member (Coord (x-1) (y-1)) px), let n=len (\i->Coord (x+i) (y+i)), n>=2 ]
  ++[ ADiag (x-n+1) y n DownLeft | Coord x y<-S.toList px, not (S.member (Coord (x+1) (y-1)) px), let n=len (\i->Coord (x-i) (y+i)), n>=2 ]
  where len f=length (takeWhile (\i->S.member (f i) px) [0..])

isSolid :: PixelSet -> Bool
isSolid px=let (w,h)=maskDims px in S.size px==w*h

diagOf :: PixelSet -> Maybe SAST
diagOf px=let (w,h)=maskDims px; n=S.size px in
  if w/=h || n/=w || n<2 then Nothing
  else if px==evalAST (ADiag 0 0 n DownRight) then Just (ADiag 0 0 n DownRight)
  else if px==evalAST (ADiag 0 0 n DownLeft) then Just (ADiag 0 0 n DownLeft) else Nothing

-- Non-trivial Kronecker factorisations of a normalised mask: (A, B) with
-- mask == Mul A B, A = block occupancy, B = the common block (filling its box).
mulFactorizations :: PixelSet -> [(PixelSet,PixelSet)]
mulFactorizations px=
  [ (a,b)
  | let (w,h)=maskDims px, w*h>1
  , wb<-[d | d<-[1..w], w `mod` d==0], hb<-[d | d<-[1..h], h `mod` d==0]
  , let wa=w `div` wb; ha=h `div` hb
  , (wa,ha)/=(1,1), (wb,hb)/=(1,1)
  , let offs=[(u,v) | v<-[0..hb-1], u<-[0..wb-1]]
        blockBits i j=[S.member (Coord (i*wb+u) (j*hb+v)) px | (u,v)<-offs]     -- lazy: comparisons stop at the first difference
        blocks=[(i,j) | j<-[0..ha-1], i<-[0..wa-1]]
  , (i0,j0):_<-[[ij | ij@(i,j)<-blocks, or (blockBits i j)]]
  , let pat=blockBits i0 j0
  , all (\(i,j)->let bb=blockBits i j in not (or bb) || bb==pat) blocks
  , let b=S.fromList [Coord u v | ((u,v),True)<-zip offs pat]
  , maskDims b==(wb,hb)
  , let a=S.fromList [Coord i j | (i,j)<-blocks, or (blockBits i j)] ]

-- 4-connected components (set-frontier flood fill)
componentsOf :: PixelSet -> [PixelSet]
componentsOf px0=go px0
  where
    go r=case S.minView r of
      Nothing->[]
      Just (s,_)->let c=grow (S.singleton s) (S.singleton s) (S.delete s r) in c:go (S.difference r c)
    grow comp frontier remaining
      | S.null frontier = comp
      | otherwise = let nb=S.intersection remaining (S.fromList [Coord (x+dx) (y+dy) | Coord x y<-S.toList frontier, (dx,dy)<-[(1,0),(-1,0),(0,1),(0,-1)]])
                    in grow (S.union comp nb) nb (S.difference remaining nb)

-- ---------------------------------------------------------------- induction

data InduceCfg = InduceCfg
  { icDiag :: Bool        -- Diag leaves (Mono8 objects only)
  , icMul :: Bool         -- Mul normal forms
  , icMaxLeaves :: Int    -- leaf budget of the universe
  , icMaxTies :: Int      -- tied minimal ASTs kept (the rest is counted as truncated)
  , icWork :: Int         -- work units per induction call (shared by all sub-masks; a node costs 1 + cells/16)
  , icMaxCells :: Int     -- masks with more cells are not induced (TooLarge: a declared bound, never a minimality claim)
  } deriving (Eq,Ord,Show)
induceCfgDefault :: InduceCfg
induceCfgDefault=InduceCfg False True 4 12 4000 300

data Induction = Induction { inCost :: Maybe Int, inASTs :: [SAST], inTiesTruncated :: Bool, inWorkTruncated :: Bool, inWork :: Int, inTooLarge :: Bool } deriving (Eq,Show)

induceStatusText :: Induction -> String
induceStatusText r | inTooLarge r = "TooLarge"
induceStatusText r=case (inCost r,inWorkTruncated r) of
  (Just _,False)->"MinimalInUniverse"
  (Just _,True)->"BoundedBest"
  (Nothing,False)->"AboveBudget"
  (Nothing,True)->"WorkTruncated"

data Res = Res { rCost :: Maybe Int, rASTs :: [SAST], rTies :: Bool, rTrunc :: Bool }
-- memo: per normalised mask, the leaf bound it was searched under and the result
type Memo = (M.Map PixelSet (Int,Res), Int)

-- All minimum-leaf ASTs of a mask (any position: the ASTs live in the mask's normalised frame).
induceMask :: InduceCfg -> PixelSet -> Induction
induceMask cfg px0
  | S.null px0 = Induction Nothing [] False False 0 False
  | S.size px0>icMaxCells cfg = Induction Nothing [] False False 0 True
  | otherwise = let (r,(_,w))=best cfg (icMaxLeaves cfg) (M.empty,0) (normalizeMask px0) in Induction (rCost r) (rASTs r) (rTies r) (rTrunc r) w False

-- Branch and bound: all minimum ASTs with at most k leaves (Nothing = none within k).
-- A result found under bound k0 with cost c <= k0 is the minimum in the universe, so it
-- answers every later query; a Nothing under k0 answers queries with k <= k0 only.
best :: InduceCfg -> Int -> Memo -> PixelSet -> (Res,Memo)
best cfg k memo@(mp,w) px
  | k<1 = (Res Nothing [] False False,memo)
  | otherwise = case M.lookup px mp of
      Just (_,r) | Just c<-rCost r -> (if c<=k then r else Res Nothing [] False (rTrunc r),memo)
      Just (k0,r) | k<=k0 -> (r,memo)
      _->let (r,(mp',w'))=compute cfg k (mp,w) px in (r,(M.insert px (k,r) mp',w'))

compute :: InduceCfg -> Int -> Memo -> PixelSet -> (Res,Memo)
compute cfg k (mp,work0) px
  | isSolid px = (Res (Just 1) [ARect 0 0 w h] False False,(mp,work0+1))
  | icDiag cfg, Just d<-diagOf px = (Res (Just 1) [d] False False,(mp,work0+1))
  | k<2 = (Res Nothing [] False False,(mp,work0+1))
  | work0>=icWork cfg = (Res Nothing [] False True,(mp,work0))
  | otherwise =
      let memo0=(mp,work0+1+S.size px `div` 16)
          -- options are explored with the best bound found so far (ties kept)
          step (acc,bnd,m) opt=let (os,m')=opt bnd m in (acc++os,minimum (bnd:[c | (Just c,_,_,_)<-os]),m')
          -- diff: Diff (Rect bbox) X, X induced on the complement inside the box
          comp=S.difference (S.fromList [Coord x y | x<-[0..w-1], y<-[0..h-1]]) px
          diffOpt bnd m=if S.null comp then ([],m) else
            let (ox,oy)=minCorner comp; (rc,m')=best cfg (bnd-1) m (normalizeMask comp)
            in ([(fmap (+1) (rCost rc),[ADiff (ARect 0 0 w h) (translateAST ox oy a) | a<-rASTs rc],rTies rc,rTrunc rc)],m')
          -- mul: every Kronecker factorisation (left factor first, the right factor gets the remaining budget)
          mulOpt (a,b) bnd m=
            let (ra,m1)=best cfg (bnd-1) m a
            in case rCost ra of
                 Nothing->([(Nothing,[],False,rTrunc ra)],m1)
                 Just ca->let (rb,m2)=best cfg (bnd-ca) m1 b
                          in ([((+ca) <$> rCost rb,[AMul x y | x<-rASTs ra, y<-rASTs rb],rTies ra || rTies rb,rTrunc ra || rTrunc rb)],m2)
          muls=if icMul cfg then [mulOpt f | f<-mulFactorizations px] else []
          -- components: union of the components' induced ASTs (each within the budget left by the others' minimum of 1)
          comps=componentsOf px
          compOpt bnd m=if length comps<2 || length comps>bnd then ([],m) else
            let stepC (acc,m',left) cpx=let (ox,oy)=minCorner cpx; (rc,m'')=best cfg left m' (normalizeMask cpx) in ((ox,oy,rc):acc,m'',left-maybe left id (rCost rc)+1)
                (parts,m2,_)=foldl' stepC ([],m,bnd-length comps+1) comps
                cost=fmap sum (mapM (\(_,_,r)->rCost r) parts)
                combos=take (icMaxTies cfg+1) (map (foldr1 AUnion . sort) (sequence [[translateAST ox oy a | a<-rASTs r] | (ox,oy,r)<-reverse parts]))
            in ([(cost,combos,any (\(_,_,r)->rTies r) parts,any (\(_,_,r)->rTrunc r) parts)],m2)
          (opts0,bound0,memo3)=foldl' step ([],k,memo0) ([diffOpt]++muls++[compOpt])
          -- cover: exact minimum set cover by maximal pieces, only up to the best bound found so far (ties included)
          (_,work3)=memo3
          (coverOpt,coverWork,coverTrunc)=coverSearch cfg bound0 (icWork cfg-work3) px
          memo4=(fst memo3,work3+coverWork)
          opts=[(c,as,t,tr) | (Just c,as,t,tr)<-opts0++coverOpt, c<=k]
          anyTrunc=coverTrunc || or [tr | (_,_,_,tr)<-opts0]
      in case opts of
           []->(Res Nothing [] False anyTrunc,memo4)
           _->let c=minimum [x | (x,_,_,_)<-opts]
                  asts=nub (concat [as | (x,as,_,_)<-opts, x==c])
                  ties=length asts>icMaxTies cfg || or [t | (x,_,t,_)<-opts, x==c]
              in (Res (Just c) (take (icMaxTies cfg) asts) ties anyTrunc,memo4)
  where (w,h)=maskDims px

-- Minimum covers of the mask by maximal pieces with at most `bound` pieces
-- (all covers of the minimum size), by iterative deepening on the first uncovered cell.
coverSearch :: InduceCfg -> Int -> Int -> PixelSet -> ([(Maybe Int,[SAST],Bool,Bool)],Int,Bool)
coverSearch cfg bound budget px
  | bound<2 || budget<=0 = ([],0,budget<=0 && bound>=2)
  | otherwise = deepen 2 0
  where
    pieces=[(p,evalAST p) | p<-maximalRects px++(if icDiag cfg then maximalDiags px else [])]
    byCell=M.fromListWith (++) [(c,[i]) | (i,(_,cells))<-zip [0::Int ..] pieces, c<-S.toList cells]
    pieceArr=M.fromList (zip [0::Int ..] pieces)
    deepen d work
      | d>bound = ([],work,False)
      | otherwise =
          let (found,work',trunc)=dfs d px [] work
              covers=nub [sort is | is<-found]
          in if trunc then (mk d covers,work',True)
             else if null covers then deepen (d+1) work' else (mk d covers,work',False)
    mk d covers=[(Just d,[foldr1 AUnion (sort [fst (pieceArr M.! i) | i<-is]) | is<-take (icMaxTies cfg+1) covers],length covers>icMaxTies cfg,False) | not (null covers)]
    -- returns (covers as piece index lists, work, truncated)
    dfs d uncovered chosen work
      | S.null uncovered = ([chosen],work,False)
      | d==0 = ([],work,False)
      | work>=budget = ([],work,True)
      | otherwise =
          let p=S.findMin uncovered
              cands=[i | i<-M.findWithDefault [] p byCell, i `notElem` chosen]
              go [] acc w t=(acc,w,t)
              go (i:is) acc w t=let (r,w',t')=dfs (d-1) (S.difference uncovered (snd (pieceArr M.! i))) (i:chosen) (w+1+S.size uncovered `div` 16) in if t' then (acc++r,w',True) else go is (acc++r) w' t
          in go cands [] work False

inductionJSON :: Induction -> String
inductionJSON r=jobj [("status",jstr (induceStatusText r)),("min_leaves",jmaybe show (inCost r)),("minimal_asts",jarr (map (jstr . astText) (inASTs r)))
  ,("root_forms",jarr (map (jstr . astRootForm) (inASTs r))),("ties_truncated",jbool (inTiesTruncated r)),("work",show (inWork r))]

-- ---------------------------------------------------------------- nodes

data NodeK = NSub | NMinuend | NLeft | NRight | NOverlap deriving (Eq,Ord,Show,Enum,Bounded)
nodeKText :: NodeK -> String
nodeKText k=case k of NSub->"Subtrahend"; NMinuend->"Minuend"; NLeft->"LeftFactor"; NRight->"RightFactor"; NOverlap->"UnionOverlap"

-- a node value: frame width, frame height, cells in that frame
type NodeValue = (Int,Int,PixelSet)

-- The node of one AST rooted at the object's frame (w,h).  Subtrahend /
-- minuend / overlap stay in the object's frame (clipped to it); the factors
-- of a Mul live in their own normalised frames.
nodeOf :: (Int,Int) -> NodeK -> SAST -> Maybe NodeValue
nodeOf (w,h) k a=case (k,a) of
  (NSub,ADiff _ s)->Just (w,h,clip (evalAST s))
  (NMinuend,ADiff m _)->Just (w,h,clip (evalAST m))
  (NLeft,AMul l _)->let p=normalizeMask (evalAST l); (fw,fh)=maskDims p in Just (fw,fh,p)
  (NRight,AMul _ r)->let p=normalizeMask (evalAST r); (fw,fh)=maskDims p in Just (fw,fh,p)
  (NOverlap,AUnion l r) | leaf l && leaf r, let i=S.intersection (evalAST l) (evalAST r), not (S.null i)->Just (w,h,i)
  _->Nothing
  where clip=S.filter (\(Coord x y)->x>=0 && y>=0 && x<w && y<h)
        leaf t=case t of ARect{}->True; ADiag{}->True; _->False

-- The node over ALL minimal ASTs: unavailable when no minimal AST has the
-- form, ambiguous when tied ASTs disagree on its value.
resolveNode :: (Int,Int) -> NodeK -> [SAST] -> Either String NodeValue
resolveNode fr k asts=case nub [v | a<-asts, Just v<-[nodeOf fr k a]] of
  []->Left ("NodeUnavailable: no minimal AST has a "++nodeKText k++" node")
  [v]->Right v
  vs->Left ("AmbiguousNode: "++show (length vs)++" tied minimal ASTs give different "++nodeKText k++" values")

-- One bounded, constrained non-minimal interpretation query (asked only when
-- a complete program needs the node and no minimal AST provides it):
--   Subtrahend/Minuend  interpret the mask as Diff (Rect bbox) X (unique: X = bbox \ mask)
--   Left/RightFactor    the unique non-trivial Kronecker factorisation (several = ambiguous)
-- Returns the node and the leaf count of the interpretation (its C_Shape).
onDemandNode :: InduceCfg -> NodeK -> PixelSet -> Either String (NodeValue,Int)
onDemandNode cfg k px0=
  let px=normalizeMask px0; (w,h)=maskDims px
      box=S.fromList [Coord x y | x<-[0..w-1], y<-[0..h-1]]
      comp=S.difference box px
  in case k of
       _ | k==NSub || k==NMinuend ->
           if S.null comp then Left "NoDiffInterpretation: the mask fills its bounding box"
           else case inCost (induceMask cfg comp) of
                  Nothing->Left "InterpretationAboveBudget: the complement exceeds the leaf budget"
                  Just c->Right (if k==NSub then (w,h,comp) else (w,h,box),1+c)
       _ | k==NLeft || k==NRight ->
           if not (icMul cfg) then Left "NoMulInterpretation: Mul disabled" else
           case mulFactorizations px of
             []->Left "NoMulInterpretation: no non-trivial block factorisation"
             [(a,b)]->case (inCost (induceMask cfg a),inCost (induceMask cfg b)) of
               (Just ca,Just cb)->let p=if k==NLeft then a else b; (fw,fh)=maskDims p in Right ((fw,fh,p),ca+cb)
               _->Left "InterpretationAboveBudget: a factor exceeds the leaf budget"
             fs->Left ("AmbiguousInterpretation: "++show (length fs)++" block factorisations")
       _->Left "NoInterpretation: the union overlap is observed on minimal ASTs only"
