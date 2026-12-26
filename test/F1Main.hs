-- Stage F1 unit tests: Shape algebra semantics, minimal-AST induction, nodes and
-- on-demand interpretation, Mono8 extraction, interpreter errors, the F0 <-> F1
-- differential, permutation invariance, shared cost, leak keys and the
-- refinement differential of the search.
module Main (main) where

import Latent.Grid
import Synthesis.Collection.Geometry.View (ViewId(..))
import Synthesis.Collection.Construct.Types
import Synthesis.Collection.Construct.ShapeAlg
import Synthesis.Collection.Construct.F1Lang
import Synthesis.Collection.Construct.F1Constraint
import Synthesis.Collection.Construct.F1Search
import Synthesis.Collection.Construct.Program (ConstructProgram(..), Constructor(..), UniqueSel(..), RefExpr(..), SetExpr(..), AnchorExpr(..), CanvasExpr(..), BgExpr(..), mkConstructProgram, runConstructProgram, programJSON)
import Synthesis.Collection.Output.MapConstruct (Component(..), ColourSpec(..))
import qualified Data.Set as S
import qualified Data.IntSet as IS
import qualified Data.Map.Strict as M
import Data.List (isInfixOf)
import System.Exit (exitFailure)
import Control.Monad (unless)

cells :: [(Int,Int)] -> S.Set Coord
cells=S.fromList . map (uncurry Coord)
g :: [[Int]] -> Grid
g=either error id . mkGrid
solid :: Int -> Int -> [(Int,Int)]
solid w h=[(x,y) | x<-[0..w-1], y<-[0..h-1]]
ring :: Int -> Int -> [(Int,Int)]
ring w h=[p | p@(x,y)<-solid w h, x==0 || y==0 || x==w-1 || y==h-1]
plus :: [(Int,Int)]
plus=[(1,0),(0,1),(1,1),(2,1),(1,2)]

check :: String -> Bool -> IO Bool
check name ok=do putStrLn ((if ok then "PASS " else "FAIL ")++name); pure ok

main :: IO ()
main=do
  let cfg=induceCfgDefault
      ind=induceMask cfg . cells
      v4=F1View LegacyView Mono4; v8=F1View LegacyView Mono8
      mulAB=AMul (ARect 0 0 2 1) (ADiff (ARect 0 0 3 3) (ARect 1 1 1 1))
      mulBA=AMul (ADiff (ARect 0 0 3 3) (ARect 1 1 1 1)) (ARect 0 0 2 1)
      all3=[ [(x,y) | k<-[0..8], odd (bits `div` (2^k)), let x=k `mod` 3, let y=k `div` 3] | bits<-[1..511::Int] ]
      sound c m=let r=induceMask c (cells m) in all (\a->evalAST a==normalizeMask (cells m) && Just (astLeaves a)==inCost r) (inASTs r) && (inCost r==Nothing)==null (inASTs r)
      kronLat=[(i*3+u,j*3+v) | (i,j)<-solid 2 2, (u,v)<-plus]
      lTromBlocks=[(i*2+u,j*2+v) | (i,j)<-[(0,0),(0,1),(1,1)], (u,v)<-solid 2 2]
      diag n=[(k,k) | k<-[0..n-1]]
      gDiag=g [[3,0,0,0],[0,3,0,0],[0,0,3,0],[0,0,0,5]]
      scale2=F1Program FLayerFrame (BBlank (CLitF 0)) (MapEach (SObjects v4)) (HMul (HInCanvas OVar) (HRect (ILit 2) (ILit 2))) (CColourOf OVar) (COrigin,COrigin)
      gPat=g [[1,0],[2,1]]
      gTwo=g [[0,0,0,0,0,0],[0,4,4,0,0,0],[0,4,4,0,7,0],[0,0,0,0,7,0],[0,0,0,0,0,0]]
      conflict=F1Program FAsInput (BBlank (CLitF 0)) (MapEach (SObjects v4)) (HRect (ILit 3) (ILit 3)) (CColourOf OVar) (COrigin,COrigin)
      layerKeep=F1Program FLayerFrame (BBlank (CLitF 0)) (MapEach (SObjects v4)) (HObj OVar) (CColourOf OVar) (CKeep OVar,CKeep OVar)
      outside=F1Program FAsInput (BBlank (CLitF 0)) (MapEach (SObjects v4)) (HRect (ILit 3) (ILit 1)) (CColourOf OVar) (CAfter OVar,CKeep OVar)
      f0Crop=mkConstructProgram "test" (Place (SelectUnique LargestArea (ExtractObjects LegacyView)) [KeepSource SourceColour] (AnchorLiteral 0 0) TightBounds (BgLiteral 0))
      f1Crop=F1Program FLayerFrame (BBlank (CLitF 0)) (With (OUnique 1 (SObjects v4))) (HObj OVar) (CColourOf OVar) (COrigin,COrigin)
      f0Fill=mkConstructProgram "test" (Place (SelectUnique TheOnly (ExtractObjects LegacyView)) [KeepSource SourceColour,FillInterior (ConstColour 2)] AnchorKeepSource CanvasAsInput (BgLiteral 0))
      f1Fill=F1Program FAsInput BKeepInput (With (OUnique 0 (SObjects v4))) (HDiff (HFrame (HObj OVar)) (HObj OVar)) (CLitF 2) (CKeep OVar,CKeep OVar)
      gRing=g [[0,0,0,0,0,0],[0,5,5,5,5,0],[0,5,0,0,5,0],[0,5,5,5,5,0],[0,0,0,0,0,0]]
      testGrids=[gTwo,gRing,g [[0,3,3,0],[0,3,0,0],[0,0,0,0]],g [[6,6,6],[6,0,6],[6,6,6]]]
      a=HPart (SObjects v4) (Part AX 2 0); b=HPart (SObjects v4) (Part AX 2 1)
      xorP=F1Program FLayerFrame (BBlank (CLitF 0)) Once (HUnion (HDiff a b) (HDiff b a)) (CLitF 3) (COrigin,COrigin)
      pairsScale=[(gPat,g [[1,1,0,0],[1,1,0,0],[2,2,1,1],[2,2,1,1]]),(g [[3,3],[0,3]],g [[3,3,3,3],[3,3,3,3],[0,0,3,3],[0,0,3,3]]),(g [[0,5,0]],g [[0,0,5,5,0,0],[0,0,5,5,0,0]])]
      rFull=searchF1 f1FullCfg pairsScale
      rNoRef=searchF1 f1FullCfg {fcRefinement=False} pairsScale
      rCons=searchF1 f1ConstructCfg pairsScale
      -- Bidirectional constraint propagation checks
      trOk=propagateTranslate (Dimensions 4 4) [Coord 2 2,Coord 3 2] [Coord 2 2] (2,2) FrameAny
      trBad=propagateTranslate (Dimensions 4 4) [Coord 2 2] [Coord 1 2] (2,2) FrameAny
      tcBase=TaskConstraint [[ShapeConstraint (IS.fromList [0,1]) (IS.fromList [64,65]) (FrameExact 2 2)]] [[PosFixed 0 0]] [[]] Nothing (Just [[(2,2)]]) True False False FLayerFrame [M.empty] [Dimensions 2 2] [[1]]
      valA=[[Right (2,2,IS.fromList [0])]]
      valAWithForb=[[Right (2,2,IS.fromList [0,1,64])]]
      valMulR=[[Right (2,2,IS.fromList [0,1,64,65])]]
      tcMul=TaskConstraint [[ShapeConstraint (IS.fromList [0,1,64,65]) (IS.fromList [2,3,66,67]) (FrameExact 4 2)]] [[PosFixed 0 0]] [[]] Nothing (Just [[(4,2)]]) True False False FLayerFrame [M.empty] [Dimensions 4 2] [[1]]
      xorPairs=[(g [[1,0,0,1],[0,1,1,0]],g [[3,3],[3,3]]),(g [[1,1,0,1],[0,0,1,0]],g [[3,0],[3,0]])]
      rXor=searchF1WithUniverse (f1TotalCostCfg {fcMono8=False,fcActivation=False,fcMaxShapeCost=11}) [Once] [a,b] xorPairs
      -- Multi-object unassigned demand: two objects of colour 1 could both cover (1,1)
      gMulti=g [[1,0,0],[0,0,0],[0,0,1]]
      gMultiOut=g [[1,1,0],[1,1,1],[0,1,1]]
      envMulti=f1Env Nothing gMulti
      bindsMulti=case evalSetF1 envMulti (SObjects v4) of Right (vw,_,os)->[[Just (Binding vw o) | o<-os]]; Left _->[[]]
      omMulti=M.fromList [(Coord x y,c) | (y,row)<-zip [0..] (rows gMultiOut), (x,c)<-zip [0..] row]
      byColMulti=M.fromListWith (++) [(c,[p]) | (p,c)<-M.toList omMulti]
      reqMulti=S.fromList [p | (p,c)<-M.toList omMulti, cell gMulti p/=Just c]
      tcMulti=buildTaskConstraint FAsInput (CKeep OVar,CKeep OVar) [envMulti] bindsMulti [[1,1]] [omMulti] [byColMulti] [dimensions gMultiOut] [reqMulti]
  rs<-sequence
    [ check "eval Rect/Union(overlap)/Diff" (evalAST (AUnion (ARect 0 0 2 1) (ARect 1 0 2 1))==cells [(0,0),(1,0),(2,0)] && evalAST (ADiff (ARect 0 0 3 3) (ARect 1 1 1 1))==cells (ring 3 3))
    , check "eval Diag both directions" (evalAST (ADiag 0 0 3 DownRight)==cells (diag 3) && evalAST (ADiag 0 0 3 DownLeft)==cells [(2,0),(1,1),(0,2)])
    , check "Mul is block replacement and non-commutative" (evalAST mulAB==cells [(x+3*i,y) | i<-[0,1], (x,y)<-ring 3 3] && evalAST mulAB/=evalAST mulBA && S.size (evalAST mulBA)==16)
    , check "induce solid = one Rect" (inCost (ind (solid 4 3))==Just 1 && inASTs (ind (solid 4 3))==[ARect 0 0 4 3])
    , check "induce ring = Diff, 2 leaves" (inCost (ind (ring 4 4))==Just 2 && any ((=="Diff") . astRootForm) (inASTs (ind (ring 4 4))))
    , check "induce plus = overlapping cover, 2 leaves" (inCost (ind plus)==Just 2 && all ((=="Union") . astRootForm) (inASTs (ind plus)))
    , check "induce L keeps tied ASTs (cover and Diff)" (let r=ind [(0,0),(0,1),(1,1)] in inCost r==Just 2 && length (inASTs r)>=2 && any ((=="Diff") . astRootForm) (inASTs r) && any ((=="Union") . astRootForm) (inASTs r))
    , check "induce Kronecker lattice = Mul, 3 leaves" (let r=ind kronLat in inCost r==Just 3 && any ((=="Mul") . astRootForm) (inASTs r))
    , check "Diag leaf only under Mono8" (inCost (induceMask cfg {icDiag=True} (cells (diag 4)))==Just 1 && inCost (ind (diag 4))==Just 4 && inCost (ind (diag 5))==Nothing)
    , check "every minimal AST of every 3x3 mask evaluates to the mask with leaves = cost" (all (sound cfg) all3 && all (sound cfg {icDiag=True}) all3)
    , check "the 5-leaf X pattern is AboveBudget, few 3x3 masks exceed 4 leaves" (length [m | m<-all3, inCost (ind m)==Nothing]<=8 && inCost (ind [(0,0),(2,0),(1,1),(0,2),(2,2)])==Nothing)
    , check "too large masks are not induced" (induceStatusText (ind (solid 20 20))=="TooLarge")
    , check "node: ring subtrahend = hole" (resolveNode (3,3) NSub (inASTs (ind (ring 3 3)))==Right (3,3,cells [(1,1)]))
    , check "node: plus union overlap = centre" (resolveNode (3,3) NOverlap (inASTs (ind plus))==Right (3,3,cells [(1,1)]))
    , check "node: lattice right factor = plus" (resolveNode (6,6) NRight (inASTs (ind kronLat))==Right (3,3,cells plus))
    , check "node: unavailable is reported, not guessed" (either ("NodeUnavailable" `isInfixOf`) (const False) (resolveNode (3,3) NSub (inASTs (ind plus))))
    , check "on-demand: plus subtrahend = 4 corners, 4 leaves (corners = Diff(Rect, plus))" (onDemandNode cfg NSub (cells plus)==Right ((3,3,cells [(0,0),(2,0),(0,2),(2,2)]),4))
    , check "on-demand: solid has no Diff interpretation" (either ("NoDiffInterpretation" `isInfixOf`) (const False) (onDemandNode cfg NSub (cells (solid 3 3))))
    , check "on-demand: several factorisations are ambiguous" (either ("AmbiguousInterpretation" `isInfixOf`) (const False) (onDemandNode cfg NRight (cells lTromBlocks)))
    , check "Mono4 splits a diagonal, Mono8 keeps it" (fmap (length . sceneObjects) (extractF1 v4 gDiag)==Right 4 && fmap (length . sceneObjects) (extractF1 v8 gDiag)==Right 2)
    , check "interpreter: Kronecker scale" (runF1Program scale2 gPat==Right (g [[1,1,0,0],[1,1,0,0],[2,2,1,1],[2,2,1,1]]))
    , check "interpreter: conflicting bindings are a RenderError" (either (\e->"RenderError" `isInfixOf` e) (const False) (runF1Program conflict gTwo))
    , check "interpreter: LayerFrame needs the origin" (either ("origin" `isInfixOf`) (const False) (runF1Program layerKeep gPat))
    , check "interpreter: outside canvas is a LayoutError" (either ("OutsideCanvas" `isInfixOf`) (const False) (runF1Program outside gTwo))
    , check "differential F0 Place crop == F1 With/ObjMask" (and [either (const Nothing) Just (runConstructProgram f0Crop x)==either (const Nothing) Just (runF1Program f1Crop x) | x<-testGrids])
    , check "differential F0 Place KeepSource+FillInterior == F1 KeepInput+Diff" (runConstructProgram f0Fill gRing==runF1Program f1Fill gRing && runConstructProgram f0Fill gRing/=Right gRing)
    , check "SceneF1 dispatch through runConstructProgram" (runConstructProgram (mkConstructProgram "t" (SceneF1 scale2)) gPat==runF1Program scale2 gPat)
    , check "permutation invariance of extraction" (let base=fmap f1Grid (runF1Env (f1Env Nothing gTwo) scale2) in all (\k->fmap f1Grid (runF1Env (f1Env (Just k) gTwo) scale2)==base) [1..5])
    , check "shared cost counts a repeated definition once" (f1Cost xorP<f1TreeCost xorP && f1Cost xorP==skeletonTreeCost xorP+shapeSharedCost (fpShape xorP))
    , check "program JSON has no leak keys" (not (any (`isInfixOf` programJSON (mkConstructProgram "t" (SceneF1 xorP))) ["\"target\":","\"output\":","\"observed\":","\"test\":","\"case_index\":"]))
    , check "search finds the Kronecker scale (Full, Construct)" (frStatus rFull==F1TrainExact && frStatus rCons==F1TrainExact && maybe False (\p->"Mul(InCanvas(x), Rect(2, 2))" `isInfixOf` f1Text p) (frProgram rFull))
    , check "search: every fit re-executes exactly" (and [runF1Program p x==Right y | (_,p,_)<-frFits rFull, (x,y)<-pairsScale])
    , check "refinement changes work, not the selected program" (frProgram rFull==frProgram rNoRef && frChecks rNoRef>=frChecks rFull)
    , check "status distinguishes NoFit from truncation" (let r=searchF1 f1FullCfg {fcWorkBudget=1} pairsScale in frStatus r==F1Truncated && "WorkBudget" `elem` frTruncReasons r)
    , check "constraint: inverse translation shifts required/forbidden and rejects unreachable" (case (trOk,trBad) of (Just sc,Nothing)->scRequired sc==IS.singleton 0 && not (IS.member 1 (scForbidden sc)) && IS.member 64 (scForbidden sc); _->False)
    , check "constraint: Union propagation computes residual required and preserves forbidden" (maybe False (\tcR->case tcPerCase tcR of [[sc]]->scRequired sc==IS.singleton 1 && scForbidden sc==IS.fromList [64,65]; _->False) (propagateUnionRight tcBase KFree [[(2,2)]] valA))
    , check "constraint: Diff propagation requires removing A's forbidden cells and forbids erasing required" (maybe False (\tcR->case tcPerCase tcR of [[sc]]->scRequired sc==IS.singleton 64 && scForbidden sc==IS.fromList [0,1]; _->False) (propagateDiffRight tcBase KFree [[(2,2)]] valAWithForb))
    , check "constraint: Intersect propagation requires T and forbids A's forbidden overlap" (maybe False (\tcR->case tcPerCase tcR of [[sc]]->scRequired sc==IS.fromList [0,1] && scForbidden sc==IS.singleton 64; _->False) (propagateIntersectRight tcBase KFree [[(2,2)]] valAWithForb))
    , check "constraint: Mul propagation factorizes frame and projects req/forb to left factor" (maybe False (\tcL->case tcPerCase tcL of [[sc]]->scFrame sc==FrameExact 2 1 && scRequired sc==IS.singleton 0 && scForbidden sc==IS.singleton 1; _->False) (propagateMulLeft tcMul valMulR))
    , check "constraint: multi-object scope builds unassigned demands for shared pixels" (either (const False) (\tc->case tcPerCase tc of [scs]->length scs==2 && all shapeConsistent scs; _->False) tcMulti)
    , check "bidirectional search synthesizes XOR (depth > sub-bank cap) optimally" (frOptimal rXor && frStatus rXor==F1TrainExact && and [runF1Program p x==Right y | Just p<-[frProgram rXor], (x,y)<-xorPairs])
    ]
  let failures=length (filter not rs)
  putStrLn (show (length rs-failures)++" PASS, "++show failures++" FAIL")
  unless (failures==0) exitFailure
  where _u=(M.empty :: M.Map Int Int)
