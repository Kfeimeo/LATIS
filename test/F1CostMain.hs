-- Independent small-universe oracle: no observation quotient, bank, queue,
-- output pruning or witness code is used to construct the expected programs.
module Main (main) where

import Latent.Grid
import Synthesis.Collection.Geometry.View (ViewId(..))
import Synthesis.Collection.Construct.F1Lang
import Synthesis.Collection.Construct.F1Search
import Synthesis.Collection.Construct.Predicate
import Synthesis.Collection.Construct.ShapeAlg
import Synthesis.Collection.Construct.Types (Axis(..))
import qualified Data.Set as S
import Data.List (nub, sort)
import Control.Monad (unless)
import System.Exit (exitFailure)
import System.Environment (getArgs)
import Synthesis.Collection.Diagnostics (jobj,jarr)

g :: [[Int]] -> Grid
g=either error id . mkGrid

-- Close syntax under the actual standalone shared cost, not tree depth.
closure :: Int -> [ShapeE] -> [ShapeE]
closure limit atoms=go (S.fromList atoms)
  where
    go old=let xs=S.toList old
               next=S.union old (S.fromList [e | e<-map HFrame xs++[op a b | op<-[HUnion,HDiff,HMul],a<-xs,b<-xs],shapeSharedCost e<=limit])
           in if next==old then xs else go next

oracle :: [ShapeE] -> [(Grid,Grid)] -> [F1Program]
oracle shapes pairs=
  [p | cv<-[FAsInput | all (\(x,y)->dimensions x==dimensions y) pairs]++[FLayerFrame]
     , base<-[BKeepInput | cv==FAsInput]++map (BBlank . CLitF) (nub (0:cols))++[BBlank (CViewBg v) | v<-allF1Views False]
     , col<-cols, sh<-shapes
     , let p=F1Program cv base Once sh (CLitF col) (COrigin,COrigin)
     , all (\(x,y)->runF1Program p x==Right y) pairs]
  where cols=sort (nub (concatMap (concat . rows . snd) pairs))

check :: String -> Bool -> IO Bool
check name ok=putStrLn ((if ok then "PASS " else "FAIL ")++name)>>pure ok

main :: IO ()
main=do
  let v=F1View LegacyView Mono4
      src=SObjects v
      a=HPart src (Part AY 2 0)
      b=HPart src (Part AY 2 1)
      atoms=[a,b]
      shapes=closure 5 atoms
      cfg=f1TotalCostCfg {fcMono8=False,fcActivation=False,fcRefinement=False,fcMaxShapeCost=5,fcAlternatives=10000,fcWorkBudget=2000000,fcComboBudget=200000,fcBankBudget=100000,fcProgramBudget=100000}
      input=g [[1,0],[0,1]]
      tasks=[[(input,g [row])] | row<-[[1,0],[0,1],[1,1],[0,0],[2,0]]]
      results=[(ps,searchF1WithUniverse cfg [Once] atoms ps,oracle shapes ps) | ps<-tasks]
      minPrograms ps=let best=minimum (map f1Cost ps) in S.fromList [p | p<-ps,f1Cost p==best]
      oracleMatches (_,r,expected)=not (null expected) && frOptimal r && frCost r==Just (minimum (map f1Cost expected)) && S.fromList [p | (_,p,t)<-frFits r,Just t==frCost r]==minPrograms expected
      u=OUnique 0 (SFilter (ColourIs 1) src)
      cheap=HRect (ILit 1) (ILit 1)
      reusable=HObj u
      mk sh=F1Program FLayerFrame (BBlank (CLitF 0)) (With u) sh (CLitF 1) (COrigin,COrigin)
      sharePairs=[(g [[1,0]],g [[1]])]
      sharedRun=searchF1WithUniverse cfg [With u] [cheap,reusable] sharePairs
      aliasRun=searchF1WithUniverse cfg [Once] [HFrame a,HFrame b] [(input,g [[1,1]])]
      blockGrid=g [[1,1,0,0],[1,1,0,0],[1,1,1,1],[1,1,1,1]]
      factor p k=HNode k OVar (ExplicitInterp True False p)
      policies=[SmallestLeftFactor,LargestLeftFactor]
      reconstruct policy=F1Program FLayerFrame (BBlank (CLitF 0)) (With (OUnique 1 src)) (HMul (factor policy NLeft) (factor policy NRight)) (CLitF 1) (COrigin,COrigin)
      factorFrames=[evalShapeF1 (f1Env Nothing blockGrid) Nothing (HNode NLeft (OUnique 1 src) (ExplicitInterp True False p)) | p<-policies]
      recoloured=g [[2,2,0,0],[2,2,0,0],[2,2,2,2],[2,2,2,2]]
      factorRun=searchF1WithUniverse cfg {fcMaxShapeCost=10} [With (OUnique 1 src)] [factor SmallestLeftFactor NLeft,factor SmallestLeftFactor NRight] [(blockGrid,recoloured)]
      unboundNodeRun=searchF1WithUniverse cfg {fcMaxShapeCost=10} [Once] [HNode NLeft (OUnique 1 src) (ExplicitInterp True False SmallestLeftFactor)] [(blockGrid,g [[2,0],[2,2]])]
      crossGrid=g [[0,1,0],[1,1,1],[0,1,0]]
      diffProgram=F1Program FLayerFrame (BBlank (CLitF 0)) (With (OUnique 1 src)) (HNode NSub OVar (ExplicitInterp True False BBoxDifference)) (CLitF 2) (COrigin,COrigin)
      capped=searchF1WithUniverse cfg {fcAlternatives=1} [Once] atoms (head tasks)
      bankCut=searchF1WithUniverse cfg {fcBankBudget=1} [Once] atoms (head tasks)
      workCut=searchF1WithUniverse cfg {fcWorkBudget=1} [Once] atoms (head tasks)
      checkCut=searchF1WithUniverse cfg {fcCheckBudget=1} [Once] atoms (head tasks)
      noFit=searchF1WithUniverse cfg [Once] [cheap] [(input,g [[1,0,1]])]
      allPrograms=[F1Program cv base sc sh col pos | cv<-[FAsInput,FLayerFrame],base<-[BKeepInput,BBlank (CLitF 0)],sc<-[Once,With u,MapEach src],sh<-reusable:shapes,col<-[CLitF 1,CColourOf u],pos<-[(COrigin,COrigin),(CKeep u,CKeep u)]]
  rs<-sequence
    [check "small grammar agrees with exhaustive oracle (minimum AND all ties)" (all oracleMatches results)
    ,check "completion bound is admissible across shared contexts" (all (\p->completionLowerBound p (shapeSharedCost (fpShape p))<=f1Cost p) allPrograms)
    ,check "locally more expensive shape becomes globally cheaper through sharing" (shapeSharedCost reusable>shapeSharedCost cheap && f1Cost (mk reusable)<f1Cost (mk cheap))
    ,check "later shape tier wins before a more expensive complete candidate is checked" (frOptimal sharedRun && maybe False ((==reusable) . fpShape) (frProgram sharedRun) && frFirstFitPriority sharedRun==frCost sharedRun)
    ,check "exact candidate costs are nondecreasing" (all (\(_,r,_)->let cs=[c | (_,c,_)<-frVisit r] in cs==sort cs) results)
    ,check "observation-equivalent constructions remain available" (frObservationalAliases aliasRun>0 && frOEMerged aliasRun==0 && S.fromList [fpShape p | (_,p,_)<-frFits aliasRun]==S.fromList [HFrame a,HFrame b])
    ,check "explicit factor policies preserve different decompositions" (length (nub factorFrames)==2 && and [runF1Program (reconstruct p) blockGrid==Right blockGrid | p<-policies])
    ,check "explicit interpretation penalty is shared between its projections" (frOptimal factorRun && frShapeCost factorRun==Just 3)
    ,check "node penalties also apply to explicit object selectors outside a binder" (frOptimal unboundNodeRun && frShapeCost unboundNodeRun==Just 3)
    ,check "display cap does not stop optimality or tie exploration" (frOptimal capped && length (frFits capped)==1 && frFitsOmitted capped>0 && frChecks capped==frChecks (let (_,r,_)=head results in r))
    ,check "discarded bank work invalidates optimality and frontier bound" (not (frOptimal bankCut) && frSearchStatus bankCut=="Truncated" && frFrontierBound bankCut==Nothing)
    ,check "work/check budgets do not produce false optimality" (all (\r->not (frOptimal r) && frSearchStatus r=="Truncated") [workCut,checkCut])
    ,check "finite no-fit universe is exhausted, not truncated" (frStatus noFit==F1NoFit && frSearchStatus noFit=="Exhausted" && null (frTruncReasons noFit))
    ,check "every retained fit replays on the original interpreter" (all (\(ps,r,_)->and [runF1Program p x==Right y | (_,p,_)<-frFits r,(x,y)<-ps]) results)
    ]
  unless (and rs) exitFailure
  args<-getArgs
  case args of
    [out]->writeFile out (jobj
      [("replays",jarr [jobj [("input",show (rows x)),("expected",show (rows y)),("program",f1JSON p)]
         | (p,x,y)<-[(p,x,y) | (ps,r,_)<-results,(_,p,_)<-frFits r,(x,y)<-ps]
                    ++[(reconstruct policy,blockGrid,blockGrid) | policy<-policies]
                    ++[(diffProgram,crossGrid,g [[2,0,2],[0,0,0],[2,0,2]])]])
      ,("searches",jarr [f1ResultJSON ps r | (ps,r,_)<-results])])
    _->pure ()
