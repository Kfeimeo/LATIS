-- Bidirectional shape constraints and top-down inverse propagation for Stage F1.
--
-- A target shape requirement for one binding is represented as:
--   ShapeConstraint { scRequired, scForbidden, scFrame }
-- where cells are packed as y*64+x (matching ShapeB in F1Search).
--
-- For multi-object scopes (MapEach), required canvas pixels that could be
-- covered by multiple bindings remain in `tcUnassigned` until a binding or
-- combinator uniquely accounts for them; uniquely explainable pixels are
-- immediately pushed into that binding's `scRequired` via inverse translation.
module Synthesis.Collection.Construct.F1Constraint
  ( ShapeB, Val, Sig
  , FrameConstraint(..)
  , ShapeConstraint(..)
  , PosSpec(..)
  , UnassignedDemand(..)
  , TaskConstraint(..)
  , packCoord, unpackCoord, packPixels, unpackPixels
  , fullRectCells, fullCanvasCells
  , frameConsistent, frameSatisfies, shapeConsistent, shapeSatisfies
  , taskConsistent, taskSatisfies, taskSatisfiesUnassigned
  , buildTaskConstraint
  , propagateTranslate
  , canBeFrame, propagateFrame
  , propagateUnionOperand, propagateUnionRight
  , propagateDiffLeft, propagateDiffRight
  , propagateIntersectOperand, propagateIntersectRight
  , propagateMulRight, propagateMulLeft
  , shiftB, concatB
  , propagateTransform, propagateConcatLeft, propagateConcatRight, propagateShift
  ) where

import Latent.Grid (Coord(..), Dimensions(..))
import Synthesis.Collection.Geometry.Cover (PixelSet)
import Synthesis.Collection.Construct.Types (Axis(..), objMin)
import Synthesis.Collection.Construct.D4 (D4, d4Swaps, d4InversePacked)
import Synthesis.Collection.Construct.F1Lang
  ( CanvasF(..), CoordE(..), ShapeKind(..), F1Env, Binding, evalCoord, evalObjF1 )
import qualified Data.IntSet as IS
import qualified Data.Map.Strict as M
import qualified Data.Set as S

-- Packed shape value (frame width, frame height, packed cells y*64+x).
type ShapeB = (Int, Int, IS.IntSet)
type Val = [[Either String ShapeB]]
type Sig = [[(Int, Int)]]

-- Frame constraint for a shape expression.
data FrameConstraint
  = FrameAny
  | FrameExact !Int !Int                 -- fw == w && fh == h
  | FrameDivides !Int !Int               -- fw | w && fh | h
  | FrameMin !Int !Int                   -- fw >= minW && fh >= minH
  | FrameMax !Int !Int                   -- fw <= maxW && fh <= maxH
  | FrameBounds !Int !Int !Int !Int      -- minW <= fw <= maxW && minH <= fh <= maxH
  deriving (Eq, Ord, Show)

-- Per-binding local-coordinate constraint.
data ShapeConstraint = ShapeConstraint
  { scRequired  :: !IS.IntSet            -- local pixels that MUST be painted
  , scForbidden :: !IS.IntSet            -- local pixels that MUST NOT be painted
  , scFrame     :: !FrameConstraint
  } deriving (Eq, Ord, Show)

-- Position specification for a binding (supports both fixed offsets and CBefore).
data PosSpec
  = PosFixed !Int !Int                   -- (x0, y0) independent of frame size
  | PosBeforeX !Int !Int                 -- x0 = anchorX - fw, y0 = fixedY
  | PosBeforeY !Int !Int                 -- x0 = fixedX, y0 = anchorY - fh
  | PosBeforeXY !Int !Int                -- x0 = anchorX - fw, y0 = anchorY - fh
  deriving (Eq, Ord, Show)

-- A required canvas pixel in a multi-binding scope not yet assigned to one binding.
data UnassignedDemand = UnassignedDemand
  { udPixel    :: !Int                   -- packed canvas coord y*64+x
  , udBindings :: ![Int]                 -- binding indices that can cover it
  } deriving (Eq, Ord, Show)

-- Whole-task shape constraint across all training cases and bindings.
data TaskConstraint = TaskConstraint
  { tcPerCase    :: ![[ShapeConstraint]] -- per case, per binding
  , tcPos        :: ![[PosSpec]]         -- per case, per binding
  , tcUnassigned :: ![[UnassignedDemand]]
  , tcRequiredKind :: !(Maybe ShapeKind) -- exact required ShapeKind (e.g. Union/Diff right operand)
  , tcRequiredSig  :: !(Maybe Sig)       -- exact required frame Sig (for O(1) bank lookup)
  , tcAllowCanvasPart :: !Bool           -- False when pos /= (COrigin, COrigin)
  , tcHasBefore  :: !Bool                -- True if any binding uses CBefore
  , tcNoTransform :: !Bool               -- the goal is the operand of a Transform: a Transform root would not be in normal form
  , tcCanvas     :: !CanvasF
  , tcOutMaps    :: ![M.Map Coord Int]
  , tcOutDims    :: ![Dimensions]
  , tcColours    :: ![[Int]]
  }

-- ---------------------------------------------------------------- coordinate packing

packCoord :: Coord -> Int
packCoord (Coord x y) = y * 64 + x

unpackCoord :: Int -> Coord
unpackCoord k = Coord (k `mod` 64) (k `div` 64)

packPixels :: PixelSet -> IS.IntSet
packPixels ps = IS.fromList [packCoord p | p <- S.toList ps]

unpackPixels :: IS.IntSet -> PixelSet
unpackPixels is = S.fromList [unpackCoord k | k <- IS.toList is]

-- Full rectangle of packed cells [0..w-1] x [0..h-1].
fullRectCells :: Int -> Int -> IS.IntSet
fullRectCells w h = IS.fromList [y * 64 + x | y <- [0 .. h - 1], x <- [0 .. w - 1]]

-- Cached 30x30 local cell universe (F1 frames never exceed 30x30).
fullCanvasCells :: IS.IntSet
fullCanvasCells = fullRectCells 30 30

-- ---------------------------------------------------------------- consistency & satisfaction

frameConsistent :: FrameConstraint -> Bool
frameConsistent fc = case fc of
  FrameAny -> True
  FrameExact w h -> w >= 1 && h >= 1 && w <= 30 && h <= 30
  FrameDivides w h -> w >= 1 && h >= 1
  FrameMin mw mh -> mw <= 30 && mh <= 30
  FrameMax xw xh -> xw >= 1 && xh >= 1
  FrameBounds mw mh xw xh -> mw <= xw && mh <= xh && mw <= 30 && mh <= 30 && xw >= 1 && xh >= 1

frameSatisfies :: FrameConstraint -> (Int, Int) -> Bool
frameSatisfies fc (w, h)
  | w < 1 || h < 1 || w > 30 || h > 30 = False
  | otherwise = case fc of
      FrameAny -> True
      FrameExact ew eh -> w == ew && h == eh
      FrameDivides dw dh -> dw `mod` w == 0 && dh `mod` h == 0
      FrameMin mw mh -> w >= mw && h >= mh
      FrameMax xw xh -> w <= xw && h <= xh
      FrameBounds mw mh xw xh -> w >= mw && h >= mh && w <= xw && h <= xh

shapeConsistent :: ShapeConstraint -> Bool
shapeConsistent (ShapeConstraint req forb fc) =
  frameConsistent fc
    && IS.disjoint req forb
    && case fc of
         FrameExact w h -> allInBox w h req
         FrameMax xw xh -> allInBox xw xh req
         FrameBounds _ _ xw xh -> allInBox xw xh req
         _ -> True
  where
    allInBox w h = IS.foldl' (\ok k -> ok && (k `mod` 64) < w && (k `div` 64) < h) True

shapeSatisfies :: ShapeConstraint -> Either String ShapeB -> Bool
shapeSatisfies _ (Left _) = False
shapeSatisfies (ShapeConstraint req forb fc) (Right (fw, fh, cells)) =
  frameSatisfies fc (fw, fh)
    && req `IS.isSubsetOf` cells
    && IS.disjoint cells forb

taskConsistent :: TaskConstraint -> Bool
taskConsistent tc = all (all shapeConsistent) (tcPerCase tc)

resolvePos :: PosSpec -> Int -> Int -> (Int, Int)
resolvePos ps fw fh = case ps of
  PosFixed x0 y0 -> (x0, y0)
  PosBeforeX ax y0 -> (ax - fw, y0)
  PosBeforeY x0 ay -> (x0, ay - fh)
  PosBeforeXY ax ay -> (ax - fw, ay - fh)

kindOk :: TaskConstraint -> ShapeKind -> Bool
kindOk tc kd =
  (case tcRequiredKind tc of
     Nothing -> True
     Just rk -> kd == rk)
  && (tcAllowCanvasPart tc || (kd /= KCanvas && kd /= KPart))

-- Check whether a candidate value satisfies all per-binding constraints,
-- unassigned multi-object coverage demands, and dynamic CBefore placement.
taskSatisfies :: TaskConstraint -> ShapeKind -> Val -> Bool
taskSatisfies tc kd val =
  kindOk tc kd
    && and (zipWith caseOk (tcPerCase tc) val)
    && (not (tcHasBefore tc) || beforePlacementOk tc val)
    && taskSatisfiesUnassigned tc val
  where
    caseOk cs vs = length cs == length vs && and (zipWith shapeSatisfies cs vs)

beforePlacementOk :: TaskConstraint -> Val -> Bool
beforePlacementOk tc val =
  and [ case v of
          Left _ -> False
          Right (fw, fh, cells) ->
            case ps of
              PosFixed _ _ -> True
              _ ->
                let (x0, y0) = resolvePos ps fw fh
                in IS.foldl' (\ok k ->
                     if not ok then False
                     else let px = k `mod` 64 + x0
                              py = k `div` 64 + y0
                          in px >= 0 && py >= 0 && px < w && py < h
                             && M.lookup (Coord px py) om == Just c) True cells
      | (psj, vs, om, Dimensions w h, csj) <- zip5 (tcPos tc) val (tcOutMaps tc) (tcOutDims tc) (tcColours tc)
      , (ps, v, c) <- zip3 psj vs csj ]

taskSatisfiesUnassigned :: TaskConstraint -> Val -> Bool
taskSatisfiesUnassigned tc val =
  and [ all (demandCovered psj vs) uds
      | (psj, vs, uds) <- zip3 (tcPos tc) val (tcUnassigned tc) ]
  where
    demandCovered psj vs (UnassignedDemand px bs) =
      let (cy, cx) = px `divMod` 64
      in any (\bi -> case vs !! bi of
           Left _ -> False
           Right (fw, fh, cells) ->
             let (x0, y0) = resolvePos (psj !! bi) fw fh
                 lx = cx - x0
                 ly = cy - y0
             in lx >= 0 && ly >= 0 && lx < fw && ly < fh && IS.member (ly * 64 + lx) cells) bs

-- ---------------------------------------------------------------- inverse translation & root constraint

-- Inverse-translate a canvas target constraint by a fixed offset (x0, y0).
propagateTranslate
  :: Dimensions          -- canvas dimensions (W, H)
  -> [Coord]             -- all canvas pixels whose output colour equals the paint colour
  -> [Coord]             -- required canvas pixels assigned to this binding
  -> (Int, Int)          -- fixed translation offset (x0, y0)
  -> FrameConstraint     -- frame constraint (e.g. FrameExact W H or FrameAny)
  -> Maybe ShapeConstraint
propagateTranslate (Dimensions w h) allowedCanvas reqCanvas (x0, y0) fc0 = do
  let (boundW, boundH) = case fc0 of
        FrameExact fw fh -> (fw, fh)
        _ -> (max 30 w, max 30 h)
      universe = if boundW == 30 && boundH == 30 then fullCanvasCells else fullRectCells boundW boundH
  reqLocal <- foldl' (\acc (Coord px py) -> do
    s <- acc
    let lx = px - x0; ly = py - y0
    if lx < 0 || ly < 0 || lx >= boundW || ly >= boundH
      then Nothing
      else Just (IS.insert (ly * 64 + lx) s)) (Just IS.empty) reqCanvas
  let allowedLocal = IS.fromList
        [ (py - y0) * 64 + (px - x0)
        | Coord px py <- allowedCanvas
        , let lx = px - x0; ly = py - y0
        , lx >= 0 && ly >= 0 && lx < boundW && ly < boundH ]
      forbLocal = IS.difference universe allowedLocal
      fc1 = case fc0 of
        FrameAny | not (IS.null reqLocal) ->
          let (maxX, maxY) = maxCoords reqLocal
          in FrameMin (maxX + 1) (maxY + 1)
        _ -> fc0
      sc = ShapeConstraint reqLocal forbLocal fc1
  if shapeConsistent sc then Just sc else Nothing

maxCoords :: IS.IntSet -> (Int, Int)
maxCoords = IS.foldl' (\(mx, my) k -> (max mx (k `mod` 64), max my (k `div` 64))) (0, 0)

-- Build the initial root TaskConstraint for a skeleton.
-- Returns Left reason if any required output pixel is provably unreachable by all bindings.
buildTaskConstraint
  :: CanvasF
  -> (CoordE, CoordE)
  -> [F1Env]
  -> [[Maybe Binding]]
  -> [[Int]]
  -> [M.Map Coord Int]
  -> [M.Map Int [Coord]]
  -> [Dimensions]
  -> [S.Set Coord]
  -> Either String TaskConstraint
buildTaskConstraint cv (cxE, cyE) envs binds colours outMaps outByCol outDims reqSets = do
  let hasBefore = isBeforeC cxE || isBeforeC cyE
  posPerCase <- mapM (\(env, bsj) -> mapM (evalPosSpec env) bsj) (zip envs binds)
  perCaseAndUnassigned <- mapM buildCase (zip6 posPerCase colours outMaps outByCol outDims reqSets)
  let perCase = map fst perCaseAndUnassigned
      unassigned = map snd perCaseAndUnassigned
      reqSig = case cv of
        FLayerFrame -> Just [[(w, h) | _ <- bsj] | (bsj, Dimensions w h) <- zip binds outDims]
        FAsInput -> Nothing
      tc = TaskConstraint
        { tcPerCase = perCase
        , tcPos = posPerCase
        , tcUnassigned = unassigned
        , tcRequiredKind = Nothing
        , tcRequiredSig = reqSig
        , tcAllowCanvasPart = (cxE, cyE) == (COrigin, COrigin)
        , tcHasBefore = hasBefore
        , tcNoTransform = False
        , tcCanvas = cv
        , tcOutMaps = outMaps
        , tcOutDims = outDims
        , tcColours = colours
        }
  if taskConsistent tc
    then Right tc
    else Left "inconsistent initial shape constraint"
  where
    isBeforeC c = case c of CBefore _ -> True; _ -> False
    evalPosSpec env mb = case (cxE, cyE) of
      (CBefore ox, CBefore oy) -> do
        ax <- either (const (Left "before-x anchor undefined")) (Right . objMin AX . snd) (evalObjF1 env mb ox)
        ay <- either (const (Left "before-y anchor undefined")) (Right . objMin AY . snd) (evalObjF1 env mb oy)
        Right (PosBeforeXY ax ay)
      (CBefore ox, _) -> do
        ax <- either (const (Left "before-x anchor undefined")) (Right . objMin AX . snd) (evalObjF1 env mb ox)
        y0 <- either (const (Left "y coord undefined")) Right (evalCoord env mb AY 1 cyE)
        Right (PosBeforeX ax y0)
      (_, CBefore oy) -> do
        x0 <- either (const (Left "x coord undefined")) Right (evalCoord env mb AX 1 cxE)
        ay <- either (const (Left "before-y anchor undefined")) (Right . objMin AY . snd) (evalObjF1 env mb oy)
        Right (PosBeforeY x0 ay)
      _ -> do
        x0 <- either (const (Left "x coord undefined")) Right (evalCoord env mb AX 1 cxE)
        y0 <- either (const (Left "y coord undefined")) Right (evalCoord env mb AY 1 cyE)
        Right (PosFixed x0 y0)

    buildCase (psj, csj, om, byCol, dm@(Dimensions w h), reqSet) = do
      let baseFc = case cv of FLayerFrame -> FrameExact w h; FAsInput -> FrameAny
          canCover bi (Coord px py) targetCol =
            (csj !! bi == targetCol) && case psj !! bi of
              PosFixed x0 y0 ->
                px >= x0 && py >= y0
                  && (case baseFc of FrameExact fw fh -> px - x0 < fw && py - y0 < fh; _ -> px - x0 < 30 && py - y0 < 30)
              PosBeforeX ax y0 -> px < ax && py >= y0 && py - y0 < 30
              PosBeforeY x0 ay -> px >= x0 && px - x0 < 30 && py < ay
              PosBeforeXY ax ay -> px < ax && py < ay
          assignPixel (assignedMap, unass) p =
            case M.lookup p om of
              Nothing -> Left "required pixel outside output map"
              Just targetCol ->
                let cands = [bi | bi <- [0 .. length psj - 1], canCover bi p targetCol]
                in case cands of
                     [] -> Left ("required pixel " ++ show p ++ " unreachable by any binding")
                     [bi] -> case psj !! bi of
                       PosFixed _ _ -> Right (M.insertWith (++) bi [p] assignedMap, unass)
                       _ -> Right (assignedMap, UnassignedDemand (packCoord p) [bi] : unass)
                     _ -> Right (assignedMap, UnassignedDemand (packCoord p) cands : unass)
      (assignedMap, unass) <- foldl' (\acc p -> acc >>= \st -> assignPixel st p) (Right (M.empty, [])) (S.toList reqSet)
      scs <- mapM (\(bi, ps, c) -> case ps of
        PosFixed x0 y0 ->
          let allowedC = M.findWithDefault [] c byCol
              reqC = M.findWithDefault [] bi assignedMap
          in maybe (Left "inverse translation unsatisfiable") Right (propagateTranslate dm allowedC reqC (x0, y0) baseFc)
        _ -> Right (ShapeConstraint IS.empty IS.empty baseFc)) (zip3 [0 ..] psj csj)
      Right (scs, reverse unass)

-- ---------------------------------------------------------------- combinator propagation

-- Fast check: can HFrame A possibly satisfy tc?
-- For any binding with fixed offset and non-empty shape, cell (0,0) is always painted by HFrame A.
canBeFrame :: TaskConstraint -> Bool
canBeFrame tc =
  all (all (\sc -> not (IS.member 0 (scForbidden sc)))) (tcPerCase tc)

-- Propagate constraint from `HFrame A = T` to `A`.
-- `A`'s cells do not matter; only its frame (fw, fh) must produce FullRect(fw, fh) satisfying T.
propagateFrame :: TaskConstraint -> TaskConstraint
propagateFrame tc = tc
  { tcPerCase = map (map (\sc -> ShapeConstraint IS.empty IS.empty (scFrame sc))) (tcPerCase tc)
  , tcUnassigned = [[] | _ <- tcUnassigned tc]
  , tcHasBefore = False
  , tcNoTransform = False
  }

-- Propagate necessary constraint from `HUnion A B = T` to either operand `A` (or `B`):
-- Both operands must avoid all forbidden pixels and match the frame constraint.
propagateUnionOperand :: TaskConstraint -> TaskConstraint
propagateUnionOperand tc = tc
  { tcPerCase = map (map (\sc -> sc { scRequired = IS.empty })) (tcPerCase tc)
  , tcUnassigned = [[] | _ <- tcUnassigned tc]
  , tcNoTransform = False
  }

-- Propagate conditional residual constraint from `HUnion A B = T` given operand `A`:
--   req(B)  = req(T) \ cells(A)
--   forb(B) = forb(T)
--   frame(B) = FrameExact(frame(A)), kind(B) = kind(A)
--   unassigned(B) = unassigned(T) not already covered by A.
propagateUnionRight :: TaskConstraint -> ShapeKind -> Sig -> Val -> Maybe TaskConstraint
propagateUnionRight tc kdA sigA valA = do
  perCase' <- mapM (\(cs, vs) -> mapM updBind (zip cs vs)) (zip (tcPerCase tc) valA)
  let unass' = [ filter (not . coveredBy psj vs) uds
               | (psj, vs, uds) <- zip3 (tcPos tc) valA (tcUnassigned tc) ]
      tc' = tc
        { tcPerCase = perCase'
        , tcUnassigned = unass'
        , tcRequiredKind = Just kdA
        , tcRequiredSig = Just sigA
        , tcNoTransform = False
        }
  if taskConsistent tc' then Just tc' else Nothing
  where
    updBind (_, Left _) = Nothing
    updBind (ShapeConstraint req forb _, Right (fw, fh, cellsA)) =
      let sc = ShapeConstraint (IS.difference req cellsA) forb (FrameExact fw fh)
      in if shapeConsistent sc then Just sc else Nothing
    coveredBy psj vs (UnassignedDemand px bs) =
      let (cy, cx) = px `divMod` 64
      in any (\bi -> case vs !! bi of
           Left _ -> False
           Right (fw, fh, cellsA) ->
             let (x0, y0) = resolvePos (psj !! bi) fw fh
                 lx = cx - x0; ly = cy - y0
             in lx >= 0 && ly >= 0 && lx < fw && ly < fh && IS.member (ly * 64 + lx) cellsA) bs

-- Propagate necessary constraint from `HDiff A B = T` to minuend `A`:
--   req(A) = req(T)
--   forb(A) = empty  (B can subtract forbidden pixels out)
--   frame(A) = frame(T)
--   unassigned(A) = unassigned(T) (Diff can never add pixels).
propagateDiffLeft :: TaskConstraint -> TaskConstraint
propagateDiffLeft tc = tc
  { tcPerCase = map (map (\sc -> sc { scForbidden = IS.empty })) (tcPerCase tc)
  , tcHasBefore = False   -- A may paint forbidden cells before B removes them
  , tcNoTransform = False
  }

-- Propagate conditional residual constraint from `HDiff A B = T` given minuend `A`:
--   req(B)  = cells(A) ∩ forb(T)   (B must erase every forbidden pixel A painted)
--   forb(B) = req(T)               (B must not erase any required pixel)
--   frame(B) = FrameExact(frame(A)), kind(B) = kind(A).
-- For multi-binding unassigned pixels uniquely painted by one binding in A,
-- that pixel is also forced into forb(B) for that binding.
propagateDiffRight :: TaskConstraint -> ShapeKind -> Sig -> Val -> Maybe TaskConstraint
propagateDiffRight tc kdA sigA valA = do
  perCase' <- mapM updCase (zip6 (tcPerCase tc) (tcPos tc) valA (tcUnassigned tc) (tcOutMaps tc) (tcColours tc))
  let tc' = tc
        { tcPerCase = perCase'
        , tcUnassigned = [[] | _ <- tcUnassigned tc]
        , tcRequiredKind = Just kdA
        , tcRequiredSig = Just sigA
        , tcHasBefore = False
        , tcNoTransform = False
        }
  if taskConsistent tc' then Just tc' else Nothing
  where
    updCase (cs, psj, vs, uds, om, cols) = do
      -- For each unassigned demand, find which bindings in A covered it.
      extraForbMap <- foldl' (\acc (UnassignedDemand px bs) -> do
        m <- acc
        let (cy, cx) = px `divMod` 64
            hit = [ (bi, (cy - y0) * 64 + (cx - x0))
                  | bi <- bs
                  , Right (fw, fh, cellsA) <- [vs !! bi]
                  , let (x0, y0) = resolvePos (psj !! bi) fw fh
                  , let lx = cx - x0; ly = cy - y0
                  , lx >= 0 && ly >= 0 && lx < fw && ly < fh
                  , IS.member (ly * 64 + lx) cellsA ]
        case hit of
          [] -> Nothing                       -- A failed to cover a required pixel
          [(bi, lp)] -> Just (M.insertWith IS.union bi (IS.singleton lp) m)
          _ -> Just m) (Just M.empty) uds
      mapM (\(bi, sc, ps, v, c) -> case v of
        Left _ -> Nothing
        Right (fw, fh, cellsA) ->
          let forbT = case ps of
                PosFixed _ _ -> scForbidden sc
                _ ->
                  let (x0, y0) = resolvePos ps fw fh
                  in IS.filter (\k ->
                       let px = k `mod` 64 + x0; py = k `div` 64 + y0
                       in M.lookup (Coord px py) om /= Just c) cellsA
              reqB = IS.intersection cellsA forbT
              forbB = IS.union (scRequired sc) (M.findWithDefault IS.empty bi extraForbMap)
              scB = ShapeConstraint reqB forbB (FrameExact fw fh)
          in if shapeConsistent scB then Just scB else Nothing) (zip5 [0 ..] cs psj vs cols)

-- Propagate necessary constraint from `Intersect(A, B) = T` to either operand:
-- Both operands must contain all required pixels of T.
propagateIntersectOperand :: TaskConstraint -> TaskConstraint
propagateIntersectOperand tc = tc
  { tcPerCase = map (map (\sc -> sc { scForbidden = IS.empty })) (tcPerCase tc)
  , tcHasBefore = False
  , tcNoTransform = False
  }

-- Propagate conditional residual constraint from `Intersect(A, B) = T` given operand `A`:
--   req(B)  = req(T)
--   forb(B) = cells(A) ∩ forb(T)
--   frame(B) = FrameExact(frame(A)), kind(B) = kind(A).
propagateIntersectRight :: TaskConstraint -> ShapeKind -> Sig -> Val -> Maybe TaskConstraint
propagateIntersectRight tc kdA sigA valA = do
  perCase' <- mapM (\(cs, vs) -> mapM updBind (zip cs vs)) (zip (tcPerCase tc) valA)
  let tc' = tc
        { tcPerCase = perCase'
        , tcRequiredKind = Just kdA
        , tcRequiredSig = Just sigA
        , tcNoTransform = False
        }
  if taskConsistent tc' then Just tc' else Nothing
  where
    updBind (_, Left _) = Nothing
    updBind (ShapeConstraint req forb _, Right (fw, fh, cellsA)) =
      let sc = ShapeConstraint req (IS.intersection cellsA forb) (FrameExact fw fh)
      in if shapeConsistent sc then Just sc else Nothing

-- Propagate necessary constraint from `HMul A B = T` to right factor `B` (before choosing A):
-- If target frame is exact (W, H), B's frame must divide (W, H).
propagateMulRight :: TaskConstraint -> TaskConstraint
propagateMulRight tc = tc
  { tcPerCase = map (map (\sc -> ShapeConstraint IS.empty IS.empty (divFrame (scFrame sc)))) (tcPerCase tc)
  , tcUnassigned = [[] | _ <- tcUnassigned tc]
  , tcRequiredKind = Nothing
  , tcRequiredSig = Nothing
  , tcAllowCanvasPart = True  -- HMul result is KFree regardless of operand kinds
  , tcHasBefore = False
  , tcNoTransform = False
  }
  where
    divFrame fc = case fc of
      FrameExact w h -> FrameDivides w h
      FrameDivides w h -> FrameDivides w h
      _ -> FrameAny

-- Propagate conditional constraint from `HMul A B = T` given right factor `B`:
--   1. Check projected required pixels: {(x mod wb, y mod hb) | (x, y) ∈ req(T)} ⊆ cells(B)
--   2. Frame of A: exact quotient (W/wb, H/hb) if FrameExact, else bounded by (30/wb, 30/hb)
--   3. req(A)  = {(x div wb, y div hb) | (x, y) ∈ req(T)}
--   4. forb(A) = {(i, j) | ∃(u, v) ∈ cells(B), (i*wb + u, j*hb + v) ∈ forb(T)}.
propagateMulLeft :: TaskConstraint -> Val -> Maybe TaskConstraint
propagateMulLeft tc valB = do
  perCase' <- mapM (\(cs, vs) -> mapM updBind (zip cs vs)) (zip (tcPerCase tc) valB)
  let reqSigA =
        if all (all isExactFrame) perCase'
        then Just [[(w, h) | ShapeConstraint _ _ (FrameExact w h) <- cs] | cs <- perCase']
        else Nothing
      tc' = tc
        { tcPerCase = perCase'
        , tcUnassigned = [[] | _ <- tcUnassigned tc]
        , tcRequiredKind = Nothing
        , tcRequiredSig = reqSigA
        , tcAllowCanvasPart = True
        , tcHasBefore = False
        , tcNoTransform = False
        }
  if taskConsistent tc' then Just tc' else Nothing
  where
    isExactFrame (ShapeConstraint _ _ (FrameExact _ _)) = True
    isExactFrame _ = False
    updBind (_, Left _) = Nothing
    updBind (ShapeConstraint req forb fcT, Right (wb, hb, cellsB))
      | wb < 1 || hb < 1 || wb > 30 || hb > 30 = Nothing
      | otherwise = do
          -- Project req onto B: every (x, y) in req forces (x mod wb, y mod hb) in cellsB
          let reqBOk = IS.foldl' (\ok k ->
                if not ok then False
                else let (y, x) = k `divMod` 64
                     in IS.member ((y `mod` hb) * 64 + (x `mod` wb)) cellsB) True req
          if not reqBOk then Nothing else do
            (fcA, maxWa, maxHa) <- case fcT of
              FrameExact w h
                | w `mod` wb == 0 && h `mod` hb == 0 ->
                    let wa = w `div` wb; ha = h `div` hb
                    in Just (FrameExact wa ha, wa, ha)
                | otherwise -> Nothing
              FrameDivides w h
                | w `mod` wb == 0 && h `mod` hb == 0 ->
                    let wa = w `div` wb; ha = h `div` hb
                    in Just (FrameDivides wa ha, min 30 wa, min 30 ha)
                | otherwise -> Nothing
              FrameMin mw mh ->
                let minWa = (mw + wb - 1) `div` wb
                    minHa = (mh + hb - 1) `div` hb
                    mxW = 30 `div` wb
                    mxH = 30 `div` hb
                in if minWa <= mxW && minHa <= mxH
                   then Just (FrameBounds minWa minHa mxW mxH, mxW, mxH)
                   else Nothing
              FrameMax xw xh ->
                let mxW = min (xw `div` wb) (30 `div` wb)
                    mxH = min (xh `div` hb) (30 `div` hb)
                in if mxW >= 1 && mxH >= 1 then Just (FrameMax mxW mxH, mxW, mxH) else Nothing
              FrameBounds mw mh xw xh ->
                let minWa = (mw + wb - 1) `div` wb
                    minHa = (mh + hb - 1) `div` hb
                    mxW = min (xw `div` wb) (30 `div` wb)
                    mxH = min (xh `div` hb) (30 `div` hb)
                in if minWa <= mxW && minHa <= mxH
                   then Just (FrameBounds minWa minHa mxW mxH, mxW, mxH)
                   else Nothing
              FrameAny ->
                let mxW = 30 `div` wb; mxH = 30 `div` hb
                in Just (FrameMax mxW mxH, mxW, mxH)
            let reqA = IS.foldl' (\acc k ->
                  let (y, x) = k `divMod` 64
                  in IS.insert ((y `div` hb) * 64 + (x `div` wb)) acc) IS.empty req
                forbA = IS.foldl' (\acc k ->
                  let (y, x) = k `divMod` 64
                      u = x `mod` wb; v = y `mod` hb
                  in if IS.member (v * 64 + u) cellsB
                     then let i = x `div` wb; j = y `div` hb
                          in if i < maxWa && j < maxHa then IS.insert (j * 64 + i) acc else acc
                     else acc) IS.empty forb
                scA = ShapeConstraint reqA forbA fcA
            if shapeConsistent scA then Just scA else Nothing

-- ---------------------------------------------------------------- geometry operators (packed values)

-- Shift the cells inside the same frame; a cell leaving the frame is an error (interpreter semantics).
shiftB :: (Int, Int) -> ShapeB -> Either String ShapeB
shiftB (dx, dy) (w, h, cells)
  | IS.null cells = Right (w, h, cells)
  | otherwise =
      let moved = [(k `mod` 64 + dx, k `div` 64 + dy) | k <- IS.toList cells]
      in if all (\(x, y) -> x >= 0 && y >= 0 && x < w && y < h) moved
           then Right (w, h, IS.fromList [y * 64 + x | (x, y) <- moved])
           else Left "TranslateOutsideFrame"

-- Frames side by side along the axis; the other extent must agree.
concatB :: Axis -> ShapeB -> ShapeB -> Either String ShapeB
concatB ax (wl, hl, a) (wr, hr, c) = case ax of
  AX | hl /= hr -> Left "FrameMismatch"
     | wl + wr > 30 -> Left "ConcatFrameOver30"
     | otherwise -> Right (wl + wr, hl, IS.union a (IS.map (+ wl) c))
  AY | wl /= wr -> Left "FrameMismatch"
     | hl + hr > 30 -> Left "ConcatFrameOver30"
     | otherwise -> Right (wl, hl + hr, IS.union a (IS.map (+ (hl * 64)) c))

swapFrame :: FrameConstraint -> FrameConstraint
swapFrame fc = case fc of
  FrameAny -> FrameAny
  FrameExact w h -> FrameExact h w
  FrameDivides w h -> FrameDivides h w
  FrameMin w h -> FrameMin h w
  FrameMax w h -> FrameMax h w
  FrameBounds a b c d -> FrameBounds b a d c

inBox :: Int -> Int -> IS.IntSet -> IS.IntSet
inBox w h = IS.filter (\k -> k `mod` 64 < w && k `div` 64 < h)

-- Propagate `Transform d A = T` to the operand A (exact inverse image).
--   exact target frame (w, h): frame(A) = d^-1 (w, h), req(A) = d^-1 req(T), forb(A) = d^-1 forb(T)
--   otherwise the cell coordinates of A depend on its still unknown frame: only the
--   (possibly swapped) frame constraint is propagated and the candidate is checked after construction.
-- A quarter turn / transposition yields a free frame, so it cannot meet a non-free kind requirement.
propagateTransform :: D4 -> TaskConstraint -> Maybe TaskConstraint
propagateTransform d tc
  | tcNoTransform tc = Nothing
  | otherwise = do
      kd <- case tcRequiredKind tc of
        Nothing -> Just Nothing
        Just k | not swaps -> Just (Just k)
               | k == KFree -> Just Nothing
               | otherwise -> Nothing
      let perCase' = map (map updBind) (tcPerCase tc)
          tc' = tc
            { tcPerCase = perCase'
            , tcUnassigned = [[] | _ <- tcUnassigned tc]
            , tcRequiredKind = kd
            , tcRequiredSig = fmap (map (map (\(w, h) -> if swaps then (h, w) else (w, h)))) (tcRequiredSig tc)
            , tcAllowCanvasPart = swaps || tcAllowCanvasPart tc
            , tcHasBefore = False
            , tcNoTransform = True
            }
      if taskConsistent tc' then Just tc' else Nothing
  where
    swaps = d4Swaps d
    updBind (ShapeConstraint req forb fc) = case fc of
      FrameExact w h ->
        ShapeConstraint (d4InversePacked d (w, h) req) (d4InversePacked d (w, h) (inBox w h forb))
                        (if swaps then FrameExact h w else FrameExact w h)
      _ -> ShapeConstraint IS.empty IS.empty (if swaps then swapFrame fc else fc)

-- Propagate `Concat ax A B = T` to the left operand A (before choosing it).  A's cells keep
-- their coordinates, so A must avoid forb(T); how much of req(T) falls to A depends on its frame.
propagateConcatLeft :: Axis -> TaskConstraint -> TaskConstraint
propagateConcatLeft ax tc = tc
  { tcPerCase = map (map (\sc -> ShapeConstraint IS.empty (scForbidden sc) (leftFrame (scFrame sc)))) (tcPerCase tc)
  , tcUnassigned = [[] | _ <- tcUnassigned tc]
  , tcRequiredKind = Nothing
  , tcRequiredSig = Nothing
  , tcAllowCanvasPart = True   -- Concat is KFree regardless of operand kinds
  , tcHasBefore = False
  , tcNoTransform = False
  }
  where
    leftFrame fc = case (ax, fc) of
      (AX, FrameExact w h) -> FrameBounds 1 h (w - 1) h
      (AY, FrameExact w h) -> FrameBounds w 1 w (h - 1)
      (_, FrameMax xw xh) -> FrameMax xw xh
      (_, FrameBounds _ _ xw xh) -> FrameMax xw xh
      _ -> FrameAny

-- Propagate `Concat ax A B = T` given the left operand A (frame (wa, ha)):
--   req(T) inside A's part must already be painted by A
--   req(B), forb(B) = the part of req(T), forb(T) beyond A, shifted back by A's extent
--   frame(B): the remaining extent along the axis, A's extent across it.
propagateConcatRight :: Axis -> TaskConstraint -> Val -> Maybe TaskConstraint
propagateConcatRight ax tc valA = do
  perCase' <- mapM (\(cs, vs) -> if length cs /= length vs then Nothing else mapM updBind (zip cs vs)) (zip (tcPerCase tc) valA)
  let tc' = tc
        { tcPerCase = perCase'
        , tcUnassigned = [[] | _ <- tcUnassigned tc]
        , tcRequiredKind = Nothing
        , tcRequiredSig = Nothing
        , tcAllowCanvasPart = True
        , tcHasBefore = False
        , tcNoTransform = False
        }
  if taskConsistent tc' then Just tc' else Nothing
  where
    along k = if ax == AX then k `mod` 64 else k `div` 64
    back ext k = if ax == AX then k - ext else k - ext * 64
    updBind (_, Left _) = Nothing
    updBind (ShapeConstraint req forb fc, Right (wa, ha, cellsA)) = do
      let ext = if ax == AX then wa else ha
          across = if ax == AX then ha else wa
          (reqA, reqB) = IS.partition (\k -> along k < ext) req
          forbB = IS.map (back ext) (IS.filter (\k -> along k >= ext) forb)
          mk lo hi = if ax == AX then FrameBounds lo across hi across else FrameBounds across lo across hi
          exact n = if ax == AX then FrameExact n across else FrameExact across n
      if reqA `IS.isSubsetOf` cellsA then Just () else Nothing
      fcB <- case fc of
        FrameExact w h ->
          let total = if ax == AX then w else h
              other = if ax == AX then h else w
          in if other == across && total - ext >= 1 then Just (exact (total - ext)) else Nothing
        FrameMin mw mh ->
          let (mAlong, mAcross) = if ax == AX then (mw, mh) else (mh, mw)
          in if across >= mAcross && ext < 30 then Just (mk (max 1 (mAlong - ext)) (30 - ext)) else Nothing
        FrameMax xw xh ->
          let (xAlong, xAcross) = if ax == AX then (xw, xh) else (xh, xw)
          in if across <= xAcross && xAlong - ext >= 1 then Just (mk 1 (xAlong - ext)) else Nothing
        FrameBounds mw mh xw xh ->
          let (mAlong, mAcross, xAlong, xAcross) = if ax == AX then (mw, mh, xw, xh) else (mh, mw, xh, xw)
          in if across >= mAcross && across <= xAcross && xAlong - ext >= 1 then Just (mk (max 1 (mAlong - ext)) (xAlong - ext)) else Nothing
        _ -> if ext < 30 then Just (mk 1 (30 - ext)) else Nothing
      let scB = ShapeConstraint (IS.map (back ext) reqB) forbB fcB
      if shapeConsistent scB then Just scB else Nothing

-- Propagate `Translate v A = T` to A, given the per-binding vector values:
--   req(A) = req(T) - v (a required cell with no pre-image inside the frame is unsatisfiable)
--   forb(A) = forb(T) - v, frame(A) = frame(T).
propagateShift :: TaskConstraint -> [[Either String (Int, Int)]] -> Maybe TaskConstraint
propagateShift tc vecs = do
  perCase' <- mapM (\(cs, vs) -> if length cs /= length vs then Nothing else mapM updBind (zip cs vs)) (zip (tcPerCase tc) vecs)
  let tc' = tc
        { tcPerCase = perCase'
        , tcUnassigned = [[] | _ <- tcUnassigned tc]
        , tcHasBefore = False
        , tcNoTransform = False
        }
  if taskConsistent tc' then Just tc' else Nothing
  where
    updBind (_, Left _) = Nothing
    updBind (ShapeConstraint req forb fc, Right (dx, dy)) = do
      let pre k = let x = k `mod` 64 - dx; y = k `div` 64 - dy in if x >= 0 && y >= 0 && x < 64 && y < 64 then Just (y * 64 + x) else Nothing
      reqA <- fmap IS.fromList (mapM pre (IS.toList req))
      let forbA = IS.fromList [q | k <- IS.toList forb, Just q <- [pre k]]
          sc = ShapeConstraint reqA forbA fc
      if shapeConsistent sc then Just sc else Nothing

-- ---------------------------------------------------------------- tuple helpers

zip5 :: [a] -> [b] -> [c] -> [d] -> [e] -> [(a, b, c, d, e)]
zip5 (a:as) (b:bs) (c:cs) (d:ds) (e:es) = (a, b, c, d, e) : zip5 as bs cs ds es
zip5 _ _ _ _ _ = []

zip6 :: [a] -> [b] -> [c] -> [d] -> [e] -> [f] -> [(a, b, c, d, e, f)]
zip6 (a:as) (b:bs) (c:cs) (d:ds) (e:es) (f:fs) = (a, b, c, d, e, f) : zip6 as bs cs ds es fs
zip6 _ _ _ _ _ _ = []
