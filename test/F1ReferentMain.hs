module Main (main) where

import Latent.Grid
import Synthesis.Collection.Geometry.View (ViewId(..))
import Synthesis.Collection.Construct.F1Lang
import Synthesis.Collection.Construct.F1Search
import Synthesis.Collection.Construct.ShapeAlg (NodeK(..))
import Synthesis.Collection.Construct.Types
import Synthesis.Collection.Diagnostics (jobj,jarr)
import Data.List (isInfixOf)
import Control.Monad (unless)
import System.Environment (getArgs)
import System.Exit (exitFailure)

g :: [[Int]] -> Grid
g=either error id . mkGrid

check :: String -> Bool -> IO Bool
check name ok=putStrLn ((if ok then "PASS " else "FAIL ")++name)>>pure ok

main :: IO ()
main=do
  let view=F1View LegacyView Mono4
      source=OUnique 2 (SObjects view)
      mate=ORelated RightMate OVar
      crop=F1Program FLayerFrame (BBlank (CLitF 0)) (With source) (HObj mate) (CColourOf mate) (COrigin,COrigin)
      input=g [[0,0,0,0,0,0,0,0,0],[0,2,0,0,2,2,0,0,0],[0,0,0,0,2,0,0,0,0],[0,0,0,0,0,0,0,0,0],[0,2,2,2,0,0,0,0,0],[0,2,2,2,0,0,0,0,0],[0,0,0,0,0,0,0,0,0]]
      target=g [[2,2],[2,0]]
      heldout=g [[0,0,0,0,0,0,0,0,0],[0,0,3,0,0,3,3,3,0],[0,0,0,0,0,3,0,3,0],[0,0,0,0,0,3,3,3,0],[0,0,0,0,0,0,0,0,0],[0,3,3,3,3,0,0,0,0],[0,3,3,3,3,0,0,0,0],[0,3,3,3,3,0,0,0,0],[0,0,0,0,0,0,0,0,0]]
      heldTarget=g [[3,3,3],[3,0,3],[3,3,3]]
      ambiguous=g [[0,0,0,0,0,0,0,0,0],[0,2,0,2,2,0,2,2,0],[0,0,0,0,0,0,0,0,0]]
      missing=g [[0,0,0],[0,2,0],[0,0,0]]
      wrongColour=g [[0,0,0,0,0],[0,2,0,3,3],[0,0,0,0,0]]
      bound env=do (v,o)<-evalObjF1 env Nothing source; pure (Binding v o)
      evaluate grid reference=let env=f1Env Nothing grid in bound env >>= \binding->evalObjF1 env (Just binding) reference
      cfg=f1ReferentCfg {fcMono8=False,fcActivation=False,fcMaxShapeCost=6,fcWorkBudget=20000000}
      fitted=searchF1WithUniverse cfg [With source] [HObj mate] [(input,target),(heldout,heldTarget)]
      auto=searchF1 cfg [(input,target),(heldout,heldTarget)]
      hole=F1Program FLayerFrame (BBlank (CLitF 0)) (With source) (HNode NSub mate (ExplicitInterp True False BBoxDifference)) (CLitF 4) (COrigin,COrigin)
      holeTarget=g [[0,0,0],[0,4,0],[0,0,0]]
      returnsError word result=either (isInfixOf word) (const False) result
      transposed=g . transpose . rows
      transpose []=[]
      transpose xs | any null xs=[]
                   | otherwise=map head xs:transpose (map tail xs)
      cropRole role=crop {fpShape=HObj (ORelated role OVar),fpColour=CColourOf (ORelated role OVar)}
      flipped=g . map reverse . rows
      verticalFlip=g . reverse . rows
      containerInput=g [[5,5,5,5,5],[5,0,0,0,5],[5,0,2,0,5],[5,0,0,0,5],[5,5,5,5,5]]
      containerCrop=crop {fpShape=HObj (ORelated SmallestContainer OVar),fpColour=CColourOf (ORelated SmallestContainer OVar)}
  tests<-sequence
    [check "relative object crop executes" (runF1Program crop input==Right target)
    ,check "same query transfers across colour, size and position" (runF1Program crop heldout==Right heldTarget)
    ,check "multiple matches reject instead of choosing enumeration order" (returnsError "ambiguous" (runF1Program crop ambiguous))
    ,check "missing and different-colour mates reject" (all (returnsError "no matching" . runF1Program crop) [missing,wrongColour])
    ,check "unbound explicit parameter rejects" (either (const True) (const False) (evalObjF1 (f1Env Nothing input) Nothing mate))
    ,check "object frame follows the selected referent" (shapeKind (HObj mate)==KObj mate)
    ,check "all four directional roles execute" (runF1Program (cropRole LeftMate) (flipped input)==Right (flipped target) && runF1Program (cropRole BelowMate) (transposed input)==Right (transposed target) && runF1Program (cropRole AboveMate) (verticalFlip (transposed input))==Right (verticalFlip (transposed target)))
    ,check "smallest container uses strict containment" (runF1Program containerCrop containerInput==Right (g [[5,5,5,5,5],[5,0,0,0,5],[5,0,0,0,5],[5,0,0,0,5],[5,5,5,5,5]]))
    ,check "query result is independent of extraction identity" (all (\seed->fmap f1Grid (runF1Env (f1Env (Just seed) input) crop)==Right target) [1..8])
    ,check "relational referent supports explicit construction interpretation" (runF1Program hole heldout==Right holeTarget)
    ,check "bounded search binds relation and certifies complete program" (frOptimal fitted && frStatus fitted==F1TrainExact)
    ,check "normal generated search discovers relational program" (frStatus auto==F1TrainExact && maybe False (isInfixOf "RightMate" . f1Text) (frProgram auto))
    ,check "completion lower bound remains valid with relational subterms" (completionLowerBound crop (shapeSharedCost (fpShape crop))<=f1Cost crop)
    ]
  unless (and tests) exitFailure
  args<-getArgs
  case args of
    [path]->writeFile path (jarr [jobj [("program",f1JSON program),("input",show (rows x)),("expected",show (rows y))] | (program,x,y)<-[(crop,input,target),(crop,heldout,heldTarget),(hole,heldout,holeTarget),(containerCrop,containerInput,g [[5,5,5,5,5],[5,0,0,0,5],[5,0,0,0,5],[5,0,0,0,5],[5,5,5,5,5]])]])
    _->pure ()
