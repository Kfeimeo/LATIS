-- Development probe: run the F1 search alone on ARC task files and print the outcome.
module Main (main) where

import ARC.Dataset (loadTask, Task(..))
import Synthesis.Collection.Construct.F1Search
import Synthesis.Collection.Construct.F1Lang (f1Text)
import Control.Exception (evaluate)
import GHC.Clock (getMonotonicTimeNSec)
import System.Environment (getArgs)
import qualified Data.Map.Strict as M

main :: IO ()
main=do
  args<-getArgs
  let (mode,files)=case args of ("--construct":fs)->(f1ConstructCfg,fs); ("--norefine":fs)->(f1FullCfg {fcRefinement=False},fs); fs->(f1FullCfg,fs)
  mapM_ (one mode) files
  where
    one cfg f=do
      et<-loadTask f
      case et of
        Left e->putStrLn (f++": "++e)
        Right t->do
          t0<-getMonotonicTimeNSec
          let r=searchF1 cfg (training t)
          _<-evaluate (length (show (frRejections r))+frChecks r)
          t1<-getMonotonicTimeNSec
          putStrLn (taskId t++" "++f1StatusText (frStatus r)++" "++show (fromIntegral (t1-t0)/1e9 :: Double)++"s checks="++show (frChecks r)++" verifs="++show (frVerifications r)
            ++" skel="++show (frSkeletons r)++" entries="++show (frBankEntries r)++" combos="++show (frCombos r)++" trunc="++show (frTruncReasons r)++" cost="++show (frCost r)++" work="++show (frWork r))
          maybe (pure ()) (\p->putStrLn ("   "++f1Text p)) (frProgram r)
          putStrLn ("   rej="++show (M.toList (frRejections r)))
