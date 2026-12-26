-- LATIS Stage F1: typed Scene -> Scene synthesis via bidirectional constraint search.
-- fcTotalCost selects the derivation-preserving, certified cost scheduler.
-- The historical scheduler remains the frozen default.
--
-- A partial program is  q = (E, Gamma, Phi):  E is a Scene AST whose shape
-- position is still a typed hole, Gamma the typed environment of its scope
-- (bound object, sets, unique objects, Shape-AST facts of the bound
-- objects) and Phi the training constraints (output dims, colours, cells).
--
--   skeleton    canvas, base, scope, colour and position: every typed hole
--               except the shape.  Generated from Gamma only; a feature whose
--               precondition is not proven in Gamma (type refinement) is not
--               generated.  Sound prefix rejections include inverse-translated
--               output reachability (every required pixel must be reachable by
--               at least one binding).
--   constraints each skeleton compiles its output requirements into a
--               TaskConstraint: per-binding ShapeConstraint (required,
--               forbidden, frame) via inverse translation plus multi-object
--               unassigned coverage demands.
--   shape hole  synthesized bidirectionally: top-down recursive constraint
--               propagation through FrameOf / Union / Diff / Mul derives
--               sub-expression constraints (subset/superset/factorization/
--               residual coverage) before combining operands, meeting a
--               bounded bottom-up sub-expression bank indexed by (kind, sig)
--               and frame signature.
--   queue       one global priority queue of (skeleton, shape tier) with
--               priority = skeleton tree cost + tier (or exact admissible
--               completion lower bound under fcTotalCost).
--   check       per binding: painted cells inside the canvas and equal to
--               O_j's colour there; coverage of every cell the base cannot
--               explain.  A candidate that passes is executed on every
--               training input by the same interpreter that predicts
--               (runF1Env); only Render == O_j for all j is a fit.
--
-- Status: F1TrainExact, NoFitInBoundedGrammar (queue exhausted inside the
-- declared bounded universe with no budget hit), BudgetTruncated (any
-- budget or cap cut the search), never conflated.
module Synthesis.Collection.Construct.F1Search
  ( F1Mode(..), F1Config(..), f1Off, f1ConstructCfg, f1FullCfg, f1TotalCostCfg, f1ReferentCfg, F1Status(..), f1StatusText, f1StatusCode
  , F1Result(..), ShapeStats(..), searchF1, searchF1WithUniverse, f1MetricNames, f1Metrics, f1ResultJSON, f1ProgramCostWithShape
  ) where

import Latent.Grid
import Synthesis.Collection.Geometry.Cover (PixelSet)
import Synthesis.Collection.Construct.Types
import Synthesis.Collection.Construct.Predicate
import Synthesis.Collection.Construct.ShapeAlg
import Synthesis.Collection.Construct.F1Lang
import Synthesis.Collection.Construct.F1Constraint
import Synthesis.Collection.Diagnostics (timedForce, jstr, jobj, jarr, jbool, jmaybe)
import qualified Data.Map.Strict as M
import qualified Data.Map as ML
import qualified Data.Set as S
import qualified Data.IntSet as IS
import Data.List (sortOn, nub, foldl', sort)
import Data.Maybe (isJust, isNothing, mapMaybe, fromMaybe)
import Data.Either (isRight, rights, lefts)

data F1Mode = F1Off | F1ShapeOnly | F1Search deriving (Eq,Show)
data F1Config = F1Config
  { fcMode :: F1Mode
  , fcOnly :: Bool              -- F1-only measurement: E5 / old paths are not entered
  , fcMono8 :: Bool             -- 8-connected views (and Diag leaves) available
  , fcMul :: Bool               -- Mul constructions and Mul normal forms
  , fcActivation :: Bool        -- the specially activated features exist (centre / max / adjacent coordinates, factor and overlap nodes, projection alignment, on-demand interpretation)
  , fcRefinement :: Bool        -- features are generated only when Gamma proves their precondition; equivalent features are merged
  , fcOnDemand :: Bool          -- bounded non-minimal AST interpretation for node references
  , fcMaxShapeCost :: Int       -- shape tiers 1..max (part of the bounded grammar)
  , fcProgramBudget :: Int      -- complete-program verifications per task
  , fcCheckBudget :: Int        -- candidate checks (expanded complete programs) per task
  , fcComboBudget :: Int        -- shape combinations generated per bank
  , fcBankBudget :: Int         -- shape entries kept per bank
  , fcWorkBudget :: Int         -- binding-evaluations per task (every atom value, combination and check costs its number of (case, binding) values)
  , fcMaxScopes :: Int          -- scopes (Once / With / MapEach) considered
  , fcAlternatives :: Int       -- train-exact programs recorded at the first fit's priority
  , fcTotalCost :: Bool         -- preserve derivations; exact-cost ready queue and admissible generator bounds
  , fcReferents :: Bool         -- input-grounded unique relational object queries
  } deriving (Eq,Show)
f1Off, f1ConstructCfg, f1FullCfg :: F1Config
f1Off=F1Config F1Off False False True False False False 11 800 250000 60000 12000 20000000 24 16 False False
f1ConstructCfg=f1Off {fcMode=F1Search}
f1FullCfg=f1ConstructCfg {fcMono8=True,fcActivation=True,fcRefinement=True,fcOnDemand=True}
f1TotalCostCfg :: F1Config
f1TotalCostCfg=f1FullCfg {fcTotalCost=True,fcOnly=True}
f1ReferentCfg :: F1Config
f1ReferentCfg=f1TotalCostCfg {fcReferents=True}

data F1Status = F1TrainExact | F1NoFit | F1Truncated | F1NoLegalView | F1NotAttempted | F1ShapeSidecar deriving (Eq,Show)
f1StatusText :: F1Status -> String
f1StatusText s=case s of F1TrainExact->"F1TrainExact"; F1NoFit->"NoFitInBoundedGrammar"; F1Truncated->"BudgetTruncated"; F1NoLegalView->"NoLegalView"; F1NotAttempted->"NotAttempted"; F1ShapeSidecar->"ShapeSidecarOnly"
f1StatusCode :: F1Status -> Int
f1StatusCode s=case s of F1NotAttempted->0; F1TrainExact->1; F1NoFit->2; F1Truncated->3; F1NoLegalView->4; F1ShapeSidecar->5

data ShapeStats = ShapeStats
  { ssMasks :: Int, ssMinimal :: Int, ssBoundedBest :: Int, ssAboveBudget :: Int, ssTiedMasks :: Int, ssASTs :: Int
  , ssTooLarge :: Int, ssLeafHist :: M.Map Int Int, ssRootForms :: M.Map String Int, ssWork :: Int, ssMono8Masks :: Int
  , ssNonMinRequests :: Int, ssNonMinSuccesses :: Int, ssSamples :: [(String,String)] } deriving (Eq,Show)
emptyStats :: ShapeStats
emptyStats=ShapeStats 0 0 0 0 0 0 0 M.empty M.empty 0 0 0 0 []

data F1Result = F1Result
  { frStatus :: F1Status, frReason :: String, frProgram :: Maybe F1Program, frCost :: Maybe Int, frShapeCost :: Maybe Int
  , frFits :: [(Int,F1Program,Int)]                -- (check index, program, total cost C(H))
  , frLayers :: M.Map Int Int                       -- expanded complete programs per total-cost layer
  , frChecks :: Int, frVerifications :: Int, frFirstFitCheck :: Maybe Int, frFirstFitVerif :: Maybe Int, frFirstFitPriority :: Maybe Int
  , frRejections :: M.Map String Int                -- "type:*", "algebra:*", "output:*"
  , frSkeletons :: Int, frSkeletonsRejected :: Int, frScopes :: Int, frScopesAvailable :: Int, frAtoms :: Int
  , frBankEntries :: Int, frCombos :: Int, frOEMerged :: Int, frGated :: Int, frMergedEquivalent :: Int
  , frTruncReasons :: [String], frShape :: ShapeStats, frViews :: [F1View], frVisit :: [(Int,Int,String)], frSamples :: [(String,String)]
  , frConfig :: F1Config, frCases :: Int, frWork :: Int
  , frSearchStatus :: String, frFrontierBound :: Maybe Int, frOptimal :: Bool
  , frObservationalAliases :: Int, frFitsOmitted :: Int
  , frRelationQueries :: Int, frRelationRejected :: Int } deriving (Eq,Show)

emptyResult :: F1Config -> Int -> F1Status -> String -> F1Result
emptyResult cfg n st why=F1Result st why Nothing Nothing Nothing [] M.empty 0 0 Nothing Nothing Nothing M.empty 0 0 0 0 0 0 0 0 0 0 [] emptyStats [] [] [] cfg n 0 "NotSearched" Nothing False 0 0 0 0

-- ---------------------------------------------------------------- shape statistics (C_Shape side)

shapeStatsFor :: [(Conn,PixelSet,Induction)] -> ShapeStats
shapeStatsFor res0=
  let res=take 400 res0
      st r=induceStatusText r
  in emptyStats { ssMasks=length res, ssMinimal=length [() | (_,_,r)<-res, st r=="MinimalInUniverse"], ssBoundedBest=length [() | (_,_,r)<-res, st r=="BoundedBest"]
                , ssAboveBudget=length [() | (_,_,r)<-res, isNothing (inCost r), not (inTooLarge r)], ssTooLarge=length [() | (_,_,r)<-res, inTooLarge r], ssTiedMasks=length [() | (_,_,r)<-res, length (inASTs r)>1]
                , ssASTs=sum [length (inASTs r) | (_,_,r)<-res], ssLeafHist=M.fromListWith (+) [(maybe (-1) id (inCost r),1) | (_,_,r)<-res]
                , ssRootForms=M.fromListWith (+) [(f,1) | (_,_,r)<-res, f<-nub (map astRootForm (inASTs r))], ssWork=sum [inWork r | (_,_,r)<-res]
                , ssMono8Masks=length [() | (c,_,_)<-res, c==Mono8]
                , ssSamples=take 8 [(show (maskDims m)++(if c==Mono8 then "/8" else ""),unwords (map astText (take 2 (inASTs r)))) | (c,m,r)<-res, maybe False (>1) (inCost r)] }

-- ---------------------------------------------------------------- internal records

-- bank values: frame and packed cells (key y*64+x; frames never exceed 30); the interpreter keeps Set Coord
data Entry = Entry { enExpr :: ShapeE, enCost :: !Int, enCShape :: !Int, enVal :: Val, enKind :: ShapeKind, enSig :: Sig }

data Scope = Scope { scExpr :: ScopeE, scCost :: Int, scBinds :: [[Maybe Binding]], scView :: Maybe F1View }
data Skel = Skel { skScope :: Int, skCanvas :: CanvasF, skBase :: BaseE, skColour :: ColE, skPos :: (CoordE,CoordE), skCost :: Int, skColours :: [[Int]], skRequired :: [S.Set Coord], skConstraint :: TaskConstraint }

data Bank = Bank { bkAtomsPending :: M.Map Int [Entry], bkAtomsByTier :: M.Map Int [Entry]
                 , bkPending :: M.Map Int [Entry], bkTiers :: M.Map Int [Entry], bkBySig :: M.Map (ShapeKind,Sig) [Entry], bkByFrame :: M.Map Sig [Entry], bkAll :: [Entry]
                 , bkSeen :: S.Set (ShapeKind,Val,Maybe ShapeE), bkAtomDone :: Int, bkComboDone :: Int, bkCombos :: Int, bkEntries :: Int, bkTrunc :: Bool, bkRej :: M.Map String Int, bkOE :: Int, bkCShape :: M.Map ShapeE Int
                 , bkWork :: Int, bkLimit :: Int, bkWorkCut :: Bool
                 , bkValues :: M.Map (ShapeKind,Val) Val, bkAliases :: Int
                 , bkMemo :: M.Map (Int,[[ShapeConstraint]],[[UnassignedDemand]],Maybe ShapeKind,Maybe Sig,Bool,Bool) [Entry] }

data St = St { stQueue :: S.Set (Int,Int,Int,Int), stBanks :: M.Map (Int,CanvasF) Bank, stChecks :: Int, stVerifs :: Int
             , stFits :: [(Int,Int,F1Program,Int)], stLayers :: M.Map Int Int, stRej :: M.Map String Int, stVisit :: [(Int,Int,String)], stSamples :: [(String,String)]
             , stFirst :: Maybe (Int,Int,Int), stTrunc :: [String], stWork :: Int
             , stReady :: M.Map (Int,Int,ShapeE) Entry, stFitsOmitted :: Int }

-- C(H) of a program: shared-definition program cost + the Shape cost of its node references
f1ProgramCostWithShape :: F1Program -> Int -> Int
f1ProgramCostWithShape p cshape=f1Cost p+cshape

-- ---------------------------------------------------------------- the search

searchF1 :: F1Config -> [(Grid,Grid)] -> F1Result
searchF1=searchF1Domain Nothing

-- An explicit finite scope/atom universe, for reproducible diagnostics and
-- comparison with an independent exhaustive oracle. Normal type/evaluation
-- checks still apply; no reference program or output AST is supplied.
searchF1WithUniverse :: F1Config -> [ScopeE] -> [ShapeE] -> [(Grid,Grid)] -> F1Result
searchF1WithUniverse cfg ss aa=searchF1Domain (Just (ss,aa)) cfg

searchF1Domain :: Maybe ([ScopeE],[ShapeE]) -> F1Config -> [(Grid,Grid)] -> F1Result
searchF1Domain universe cfg pairs
  | fcMode cfg==F1Off || null pairs = emptyResult cfg n F1NotAttempted "F1 disabled"
  | null views = emptyResult cfg n F1NoLegalView "no F1 view is applicable on every training input"
  | fcMode cfg==F1ShapeOnly = (emptyResult cfg n F1ShapeSidecar "Shape algebra sidecar: minimal ASTs of every input object; no program search") {frShape=shapeStats,frViews=views}
  | otherwise = timedForce "f1_search" (\r->frChecks r+frVerifications r+length (show (frRejections r))) result
  where
    n=length pairs
    totalOrder=fcTotalCost cfg
    observedDedupe key xs=if totalOrder then xs else dedupeBy key xs
    inputs=map fst pairs; outputs=map snd pairs
    envs=map (f1Env Nothing) inputs
    views=[v | v<-allF1Views (fcMono8 cfg), all (\e->isRight (f1EnvScene e v)) envs]
    -- one induction per (connectivity, normalised mask) of the task, lazily (node atoms and statistics share it)
    allMasks=S.toList (S.fromList [(fvConn v,normalizeMask (soPixels o)) | env<-envs, v<-views, Right sc<-[f1EnvScene env v], o<-sceneObjects sc])
    memo=ML.fromList [((c,m),induceMask (induceCfgDefault {icDiag=c==Mono8,icMul=fcMul cfg}) m) | (c,m)<-allMasks]
    induceM c ip m=case ML.lookup (c,m) memo of
      Just r | niMul ip==fcMul cfg -> r
      _->induceMask (interpCfg c ip) m
    -- the sidecar induces every input object; the search reports the objects its scopes bind (the ones node references can induce)
    boundMasks=S.toList (S.fromList [(fvConn (bView b),normalizeMask (soPixels (bObj b))) | sc<-scopes, bsj<-scBinds sc, Just b<-bsj])
    shapeStats=shapeStatsFor [(c,m,memo ML.! (c,m)) | (c,m)<-(if fcMode cfg==F1ShapeOnly then allMasks else boundMasks)]
    -- a node reference of one binding: value, interpretation leaves, non-minimal requested, non-minimal succeeded
    nodeVal k ip b=
      let o=bObj b; local=normalizeMask (soPixels o); c=fvConn (bView b); ind=induceM c ip local
      in case ip of
        ExplicitInterp _ _ policy->case interpretExplicit (interpCfg c ip) policy k local of
          Right (v,cost)->(Right v,Just cost,False,False)
          Left e->(Left e,Nothing,False,False)
        Interp{}->case resolveNode (objWidth o,objHeight o) k (inASTs ind) of
           Right nv->(Right nv,inCost ind,False,False)
           Left msg | niOnDemand ip && take 15 msg=="NodeUnavailable" -> case onDemandNode (interpCfg c ip) k local of
                        Right (nv,l)->(Right nv,Just l,True,True)
                        Left e->(Left ("node "++e),Nothing,True,False)
                    | otherwise -> (Left ("node "++msg),Nothing,False,False)
    outMaps=[M.fromList [(Coord x y,c) | (y,row)<-zip [0..] (rows g), (x,c)<-zip [0..] row] | g<-outputs]
    outByCol=[M.fromListWith (++) [(c,[p]) | (p,c)<-M.toList om] | om<-outMaps]
    outDims=map dimensions outputs
    outColourSets=[S.fromList (M.elems m) | m<-outMaps]
    outCols=sort (S.toList (S.unions outColourSets))
    dimsEqual=and [dimensions i==dimensions o | (i,o)<-pairs]
    inColours=sort (foldr1 (\a b->[c | c<-a, c `elem` b]) [nub (concat (rows g)) | g<-inputs])
    act=fcActivation cfg; refine=fcRefinement cfg
    -- ---- sets (deduplicated by their per-case object pixel sets; the cheapest expression represents a bucket)
    preds=[p | p<-basePredicates inColours, p/=PAll]++[ModalColour,RarestColour]
    setCost s=case s of SObjects _->1; SFilter p st->1+predNodes p+setCost st
    predNodes p=case p of PAnd a b->1+predNodes a+predNodes b; _->1
    evalPer s=[either (const []) (\(_,_,os)->os) (evalSetF1 env s) | env<-envs]
    rawSets=[SObjects v | v<-views]++[SFilter p (SObjects v) | v<-views, p<-preds]
    setsAll=observedDedupe (\s->map (S.fromList . map soPixels) (evalPer s)) (sortOn setCost rawSets)
    setsNonEmpty=[s | s<-setsAll, all (not . null) (evalPer s)]
    setView s=case s of SObjects v->v; SFilter _ st->setView st
    -- ---- unique objects (every case)
    uniques=take 12 (observedDedupe (\o->[either (const S.empty) (soPixels . snd) (evalObjF1 env Nothing o) | env<-envs])
              [OUnique k s | s<-setsNonEmpty, k<-[0,1,2], all (\env->isRight (evalObjF1 env Nothing (OUnique k s))) envs])
    objCost o=case o of OVar->1; OUnique _ s->1+setCost s; ORelated _ anchor->1+objCost anchor
    -- ---- scopes
    mkScope sc=case sc of
      Once->Scope Once 1 [[Nothing] | _<-envs] Nothing
      With o->Scope sc (1+objCost o) [[either (const Nothing) (\(v,x)->Just (Binding v x)) (evalObjF1 env Nothing o)] | env<-envs] (either (const Nothing) (Just . fst) (evalObjF1 (head envs) Nothing o))
      MapEach s->Scope sc (1+setCost s) [[Just (Binding (setView s) x) | x<-os] | os<-evalPer s] (Just (setView s))
    -- declared bound of the grammar: a MapEach scope binds at most 30 objects per case
    scopesAvail=sortOn scCost (map mkScope (case universe of
      Just (ss,_)->nub ss
      Nothing->[Once]++[With u | u<-uniques]++[MapEach s | s<-setsNonEmpty, all ((<=30) . length) (evalPer s)]))
    scopes=take (fcMaxScopes cfg) scopesAvail
    scopeArr=M.fromList (zip [0..] scopes)
    -- Cardinality and applicability are checked on INPUTS only. The same
    -- cached query is later used by shapes, colours, coordinates and nodes.
    relatedDomains=ML.fromList [(scExpr sc,
      [reference | fcReferents cfg, scExpr sc/=Once,role<-[minBound..maxBound]
                 ,let reference=ORelated role OVar
                 ,and [isRight (evalObjF1 env binding reference) | (env,bindings)<-zip envs (scBinds sc),binding<-bindings]]) | sc<-scopes]
    relatedFor sc=ML.findWithDefault [] (scExpr sc) relatedDomains
    -- ---- skeleton features
    bgCands=let lits=[BBlank (CLitF c) | c<-nub (0:outCols)]
                litVals=[c | c<-nub (0:outCols)]
                vbs=[BBlank (CViewBg v) | v<-views, let vals=[either (const Nothing) isBackground (f1EnvScene e v) | e<-envs], all isJust vals, totalOrder || length (nub vals)>1 || all (\x->x `notElem` map Just litVals) vals]
            in lits++nub vbs
    colourCands sc=case scExpr sc of
      Once->[CLitF c | c<-outCols]
      _->CColourOf OVar:[CLitF c | c<-outCols]++[CColourOf r | r<-relatedFor sc]
    -- positions of a scope under a canvas, with the type-refinement gating; returns (offered, gated, merged)
    posFor sc cv=
      let bound=case scExpr sc of Once->False; _->True
          bs=concat (scBinds sc)
          objsB=[bObj b | Just b<-bs]
          keepOk=not refine || cv==FAsInput                                                     -- (1) canvas preserved => absolute positions
          oddAll ax=all (\o->odd (objMax ax o-objMin ax o+1)) objsB                             -- (2) odd extent => unique centre axis
          pixelAll=not totalOrder && all (\o->objWidth o==1 && objHeight o==1) objsB              -- observation alone must not erase an expression
          basic=[((COrigin,COrigin),True)]++[((CKeep OVar,CKeep OVar),keepOk) | bound]
          extra=if not (act && bound) then [] else
                  [((CMaxPt OVar,CMaxPt OVar),keepOk && not (refine && pixelAll)),((CCentre OVar,CCentre OVar),keepOk && (not refine || (oddAll AX && oddAll AY && not pixelAll)))
                  ,((CAfter OVar,CKeep OVar),keepOk),((CBefore OVar,CKeep OVar),keepOk),((CKeep OVar,CAfter OVar),keepOk),((CKeep OVar,CBefore OVar),keepOk)]
          -- (5) equal projection lengths => exact projection alignment with another unique object
          subject=case scExpr sc of With o->Just o; _->Nothing
          others=[u | Just s<-[subject], u<-uniques, u/=s]
          projEq ax u=and [ case (evalObjF1 env Nothing u,bs') of
                              (Right (_,uo),[Just b])->let o=bObj b in objMax ax uo-objMin ax uo==objMax ax o-objMin ax o
                              _->False
                          | (env,bs')<-zip envs (scBinds sc) ]
          align=if not act then [] else concat [[((CKeep u,CKeep OVar),keepOk && (not refine || projEq AX u)),((CKeep OVar,CKeep u),keepOk && (not refine || projEq AY u))] | u<-others]
          relational=[((CKeep r,CKeep r),keepOk) | r<-relatedFor sc]
          allP=basic++extra++align++relational
          merged=if refine && act && bound && pixelAll then 2 else 0
      in ([p | (p,True)<-allP],length [() | (_,False)<-allP]-merged,merged)
    -- ---- skeletons with sound prefix checks
    skelResults=concat [ mkSkel si sc cv bse col pos
                       | (si,sc)<-zip [0..] scopes, cv<-[FAsInput | dimsEqual]++[FLayerFrame]
                       , bse<-(if cv==FAsInput then [BKeepInput] else [])++bgCands, col<-colourCands sc, let (offered,_,_)=posFor sc cv, pos<-offered ]
    gatedTotal=sum [g | sc<-scopes, cv<-[FAsInput | dimsEqual]++[FLayerFrame], let (_,g,_)=posFor sc cv]
    mergedTotal=sum [m | sc<-scopes, cv<-[FAsInput | dimsEqual]++[FLayerFrame], let (_,_,m)=posFor sc cv]
    mkSkel si sc cv bse col pos=
      let dummy=F1Program cv bse (scExpr sc) (HRect (ILit 1) (ILit 1)) col pos
          cost=skeletonTreeCost dummy
          colours=[[evalColF1 env b col | b<-bsj] | (env,bsj)<-zip envs (scBinds sc)]
          bad k why=[Left (k,why)]
      in if isWith (scExpr sc) && any (any isNothing) (scBinds sc) then bad "type:ScopeUnbound" "scope object undefined on a case"
         else if cv==FLayerFrame && pos/=(COrigin,COrigin) then bad "type:LayerFrameNeedsOrigin" (show pos)
         else case [e | cs<-colours, Left e<-cs] of
           (e:_)->bad "type:ColourUndefined" (errorText e)
           []->let cvals=[[c | Right c<-cs] | cs<-colours]
                   paintCols=map S.fromList cvals
                   baseVals=case bse of
                     BKeepInput->Right Nothing
                     BBlank c->case mapM (\env->evalColF1 env Nothing c) envs of Left e->Left e; Right vs->Right (Just vs)
                   coordProbe=[ evalCoord env b ax 1 c | (env,bsj)<-zip envs (scBinds sc), b<-bsj, (ax,c)<-[(AX,fst pos),(AY,snd pos)], not (isBefore c) ]
               in case (baseVals,[e | Left e<-coordProbe]) of
                    (Left e,_)->bad "type:BaseUndefined" (errorText e)
                    (_,e:_)->bad "type:CoordUndefined" (errorText e)
                    (Right bv,[])->
                      let required=case bv of
                            Nothing->[S.fromList [p | (p,c)<-M.toList om, cell i p/=Just c] | (om,(i,_))<-zip outMaps pairs]
                            Just vs->[S.fromList [p | (p,c)<-M.toList om, c/=v] | (om,v)<-zip outMaps vs]
                          residual=case bv of
                            Nothing->or [any (\p->maybe True (`S.notMember` pc) (M.lookup p om)) (S.toList r) | (r,om,pc)<-zip3 required outMaps paintCols]
                            Just _->or [any (\p->maybe True (`S.notMember` pc) (M.lookup p om)) (S.toList r) | (r,om,pc)<-zip3 required outMaps paintCols]
                      in if residual then bad "output:BaseResidual" "cells the base cannot explain carry colours no binding paints"
                         else case buildTaskConstraint cv pos envs (scBinds sc) cvals outMaps outByCol outDims required of
                           Left why->bad "output:UnreachableRequired" why
                           Right tc->[Right (Skel si cv bse col pos cost cvals required tc)]
    isBefore c=case c of CBefore _->True; _->False
    isWith x=case x of With _->True; _->False
    skels=M.fromList (zip [0..] [s | Right s<-skelResults])
    skelRejects=M.fromListWith (+) [(k,1::Int) | Left (k,_)<-skelResults]
    -- ---- atoms of a scope
    nodeKinds=[NSub,NMinuend]++(if act then [NOverlap]++(if fcMul cfg then [NLeft,NRight] else []) else [])
    interp=Interp (fcMul cfg) (fcOnDemand cfg && act)
    ints sc=observedDedupe (\i->[[either (const (-1)) id (evalIntF1 env b i) | b<-bsj] | (env,bsj)<-zip envs (scBinds sc)])
              ([ILit 1,ILit 2,ILit 3]++concat [[INumColours s,ICount s] | s<-take 3 setsNonEmpty]++(case scExpr sc of Once->[]; _->[IWidth OVar,IHeight OVar]))
    parts=[p | ax<-[AX,AY], k<-[2,3], i<-[0..k-1], let p=Part ax k i, all (\g->isRight (partRect g p)) inputs]
    atomsFor sc=
      let bound=case scExpr sc of Once->False; _->True
          isMono8=fmap fvConn (scView sc)==Just Mono8
          boundAtoms=if not bound then [] else [HObj OVar,HInCanvas OVar,HRowBand OVar,HColBand OVar]++[HNode k OVar interp | k<-nodeKinds]
                     ++[HNode k OVar (ExplicitInterp (fcMul cfg) False policy) | totalOrder, (policy,ks)<-[(BBoxDifference,[NSub,NMinuend])]++[(p,[NLeft,NRight]) | fcMul cfg,p<-[SmallestLeftFactor,LargestLeftFactor]],k<-ks]
                     ++(if isMono8 then [HDiag i d | i<-[IWidth OVar,ILit 2,ILit 3], d<-[DownRight,DownLeft]] else [])
          is=ints sc
          rects=[HRect a b | a<-is, b<-is, a==b || a==ILit 1 || b==ILit 1]
          globalAtoms=[HSet s | s<-take 12 setsNonEmpty]++[HPart s p | s<-take 4 setsNonEmpty, p<-parts]++rects
          relationalAtoms=concat [[HObj r,HInCanvas r]++[HNode k r (ExplicitInterp (fcMul cfg) False BBoxDifference) | k<-[NSub,NMinuend]] | r<-relatedFor sc]
      in case universe of Just (_,aa)->nub aa; Nothing->boundAtoms++globalAtoms++relationalAtoms
    nodeAt env mb k o ip=case evalObjF1 env mb o of
      Left err->(Left (errorText err),Nothing,False,False)
      Right (v,x)->nodeVal k ip (Binding v x)
    valOf sc e=case e of
      HNode k o ip->[[let (v,_,_,_)=nodeAt env mb k o ip in fmap packV v | mb<-bsj] | (env,bsj)<-zip envs (scBinds sc)]
      _ | not (usesVar e) -> [replicate (length bsj) v | (v,bsj)<-zip (globalVal e) (scBinds sc)]
        | otherwise -> [[either (Left . errorText) (Right . packV) (evalShapeF1 env b e) | b<-bsj] | (env,bsj)<-zip envs (scBinds sc)]
    -- binding-independent atoms are evaluated once per case and shared by every scope and binding
    globalVals=ML.fromList [(e,[either (Left . errorText) (Right . packV) (evalShapeF1 env Nothing e) | env<-envs]) | e<-S.toList (S.fromList [a | sc<-scopes, a<-atomsFor sc, not (usesVar a)])]
    globalVal e=ML.findWithDefault [either (Left . errorText) (Right . packV) (evalShapeF1 env Nothing e) | env<-envs] e globalVals
    -- Shape cost (AST leaves of the interpretation) of a node atom: max over the training bindings; also counts non-minimal requests
    nodeInfo sc e=case e of
      HNode k o ip->
        let per=[nodeAt env mb k o ip | (env,bsj)<-zip envs (scBinds sc),mb<-bsj]
        in (maximum (0:[l | (_,Just l,_,_)<-per]),length [() | (_,_,True,_)<-per],length [() | (_,_,_,True)<-per])
      _->(0,0,0)
    interpretationCost cshapeMap e=sum (M.elems (M.fromListWith max [(key a,M.findWithDefault 0 a cshapeMap) | a<-nodeSubterms e]))
      where key a=case a of HNode _ o ip@ExplicitInterp{}->Right (o,ip); _->Left a
    mkEntry sc cshapeMap e val=let cs=interpretationCost cshapeMap e in Entry e (shapeSharedCost e+cs) cs val (shapeKind e) (sigOf val)
    -- ---- banks (bounded bottom-up sub-expression pool + top-down bidirectional constraint search)
    -- Bottom-up sub-bank is capped at buCap so high tiers are never blindly enumerated;
    -- tiers above buCap (and every root skeleton goal) are synthesized top-down via constraint propagation.
    buCap=min 4 (max 0 (fcMaxShapeCost cfg-2))
    newBank si cv=
      let sc=scopeArr M.! si
          infos=[(e,valOf sc e,nodeInfo sc e) | e<-atomsFor sc]
          cmap=M.fromList [(e,c) | (e,_,(c,_,_))<-infos, isNode e]
          kept=[(e,v) | (e,v,_)<-infos, let rs=concat v, any isRight rs, not refine || all isRight rs]
          gatedAtoms=length infos-length kept
          entries=[mkEntry sc cmap e v | (e,v)<-kept]
          (okE,rejE)=partitionWith (frameOk cv) entries
          b0=Bank (M.fromListWith (flip (++)) [(enCost x,[x]) | x<-okE]) M.empty M.empty M.empty M.empty M.empty [] S.empty 0 0 0 0 False
                  (M.fromListWith (+) ([("type:AtomGated",gatedAtoms) | gatedAtoms>0]++[(k,1) | k<-rejE])) 0 cmap (length infos*length (concat (scBinds sc))) maxBound False M.empty 0 M.empty
      in b0
    nonMin=let xs=[nodeInfo sc e | sc<-scopes, e<-atomsFor sc, isNode e] in (sum [r | (_,r,_)<-xs],sum [s | (_,_,s)<-xs])
    -- frame-level output necessary conditions of a bank (sound for every expression built on top)
    frameOk cv en=
      let ok=and [ case v of
                     Left _->True
                     Right (fw,fh,cells)->case cv of
                       FLayerFrame->fw>=1 && fh>=1 && w `mod` fw==0 && h `mod` fh==0
                       FAsInput->totalOrder || let (cw',ch')=boxDimsB cells in cw'<=w && ch'<=h
                 | (vs,Dimensions w h)<-zip (enVal en) outDims, v<-vs ]
      in if ok then Right en else Left (if cv==FLayerFrame then "output:FrameNotDivisor" else "output:CellsExceedCanvas")
    -- Finalize only atoms up to tier k (no eager bottom-up combinations).
    finalizeAtomsUpTo k bank
      | bkAtomDone bank>=k || bkTrunc bank = bank
      | otherwise = finalizeAtomsUpTo k (finalizeAtomTier (bkAtomDone bank+1) bank)
    finalizeAtomTier k bank=
      let cands=M.findWithDefault [] k (bkAtomsPending bank)
          (kept,oe,seen')=foldl' (\(acc,o,sn) en->let key=if totalOrder then (enKind en,[],Just (enExpr en)) else (enKind en,enVal en,Nothing) in if S.member key sn then (acc,o+1,sn) else (en:acc,o,S.insert key sn)) ([],0::Int,bkSeen bank) cands
          keptL=reverse kept
          room=fcBankBudget cfg-bkEntries bank
          (keptRev,values',aliases')=if totalOrder
            then foldl' intern ([],bkValues bank,bkAliases bank) (take (max 0 room) keptL)
            else (reverse (take (max 0 room) keptL),bkValues bank,bkAliases bank)
          intern (acc,vs,a) en=let key=(enKind en,enVal en) in case M.lookup key vs of
            Just value->(en {enVal=value}:acc,vs,a+1)
            Nothing->(en:acc,M.insert key (enVal en) vs,a)
          keptB=reverse keptRev
          truncE=length keptL>room
      in bank { bkAtomsPending=M.delete k (bkAtomsPending bank), bkAtomsByTier=M.insert k keptB (bkAtomsByTier bank)
              , bkSeen=seen', bkAtomDone=k, bkEntries=bkEntries bank+length keptB, bkOE=bkOE bank+(if totalOrder then 0 else oe), bkTrunc=bkTrunc bank || truncE
              , bkValues=values', bkAliases=aliases' }
    -- Lazily materialize the bounded bottom-up sub-expression bank up to min d buCap.
    ensureSubBank cv d bank=
      let target=min d buCap
          bank0=finalizeAtomsUpTo target bank
      in go target bank0
      where
        go target b
          | bkComboDone b>=target || bkTrunc b = b
          | otherwise = go target (finalizeSubTier cv (bkComboDone b+1) b)
    finalizeSubTier cv k bank=
      let atomsK=M.findWithDefault [] k (bkAtomsByTier bank)
          cands=M.findWithDefault [] k (bkPending bank)
          (kept,oe,seen')=foldl' (\(acc,o,sn) en->let key=if totalOrder then (enKind en,[],Just (enExpr en)) else (enKind en,enVal en,Nothing) in if S.member key sn then (acc,o+1,sn) else (en:acc,o,S.insert key sn)) ([],0::Int,bkSeen bank) cands
          keptL=reverse kept
          room=fcBankBudget cfg-bkEntries bank
          (keptRev,values',aliases')=if totalOrder
            then foldl' intern ([],bkValues bank,bkAliases bank) (take (max 0 room) keptL)
            else (reverse (take (max 0 room) keptL),bkValues bank,bkAliases bank)
          intern (acc,vs,a) en=let key=(enKind en,enVal en) in case M.lookup key vs of
            Just value->(en {enVal=value}:acc,vs,a+1)
            Nothing->(en:acc,M.insert key (enVal en) vs,a)
          keptC=reverse keptRev
          truncE=length keptL>room
          tierAll=atomsK++keptC
          bank1=bank { bkPending=M.delete k (bkPending bank), bkTiers=M.insert k tierAll (bkTiers bank)
                     , bkBySig=foldl' (\m en->M.insertWith (flip (++)) (enKind en,enSig en) [en] m) (bkBySig bank) tierAll
                     , bkByFrame=foldl' (\m en->M.insertWith (flip (++)) (enSig en) [en] m) (bkByFrame bank) tierAll
                     , bkAll=bkAll bank++tierAll, bkSeen=seen', bkComboDone=k, bkEntries=bkEntries bank+length keptC, bkOE=bkOE bank+(if totalOrder then 0 else oe), bkTrunc=bkTrunc bank || truncE
                     , bkValues=values', bkAliases=aliases' }
      in if bkTrunc bank1 || k>=buCap then bank1 else combineSubTier cv tierAll bank1
    combineSubTier cv new bank=foldl' (\b (idx,en)->if bkTrunc b then b else combineOne cv idx en b) bank (zip [0::Int ..] new)
      where newSet=M.fromList (zip [0::Int ..] new)
            combineOne cv' idx en b=
              let allowBin=enCost en+2<=buCap
                  older=if allowBin then [p | p<-bkAll b, enCost p<enCost en] else []
                  sameTierLater=if allowBin then [p | (j,p)<-M.toList newSet, j>=idx] else []
                  sameTierAll=if allowBin then M.elems newSet else []
                  sameSigOlder=if allowBin then [p | p<-M.findWithDefault [] (enKind en,enSig en) (bkBySig b), enCost p<enCost en] else []
                  sameSigTier=if allowBin then [p | p<-sameTierAll, enKind p==enKind en, enSig p==enSig en] else []
                  unions=[(HUnion (enExpr en) (enExpr p),en,p) | p<-sameSigOlder]++[(HUnion (enExpr en) (enExpr p),en,p) | p<-sameTierLater, enKind p==enKind en, enSig p==enSig en, enExpr p/=enExpr en]
                  unionsAll=if totalOrder then unions++[(HUnion (enExpr r) (enExpr l),r,l) | (_,l,r)<-unions]++[(HUnion (enExpr en) (enExpr en),en,en) | allowBin] else unions
                  diffs=concat [[(HDiff (enExpr en) (enExpr p),en,p),(HDiff (enExpr p) (enExpr en),p,en)] | p<-sameSigOlder]++[(HDiff (enExpr en) (enExpr p),en,p) | p<-sameSigTier, totalOrder || enExpr p/=enExpr en]
                  muls=if not (fcMul cfg) || not allowBin then [] else concat [[(HMul (enExpr en) (enExpr p),en,p),(HMul (enExpr p) (enExpr en),p,en)] | p<-older]++[(HMul (enExpr en) (enExpr p),en,p) | p<-sameTierAll]
                  frames=[(HFrame (enExpr en),en,en) | enCost en+1<=buCap, totalOrder || not (isFrame (enExpr en))]
              in foldl' (trySubCombo cv') b (frames++unionsAll++diffs++muls)
    isFrame e=case e of HFrame _->True; _->False
    trySubCombo cv b (expr,l,r)
      | bkTrunc b = b
      | bkCombos b>=fcComboBudget cfg = b {bkTrunc=True}
      | bkWork b>=bkLimit b = b {bkTrunc=True,bkWorkCut=True}
      | otherwise =
          let b'=b {bkCombos=bkCombos b+1,bkWork=bkWork b+sum [either (const 1) (\(w,h,_)->1+w*h `div` 64) v | v<-concat (enVal l)]}
              rej k=b' {bkRej=M.insertWith (+) k 1 (bkRej b')}
          in case comboVal expr (enVal l) (enVal r) of
               Left k->rej k
               Right val->
                 let en=mkEntryB b' expr val
                 in if enCost en>buCap then rej "bound:BeyondSubBankCap"
                    else case frameOk cv en of
                      Left k->rej k
                      Right _->if not totalOrder && all (all (either (const False) (\(_,_,c)->IS.null c))) val then rej "algebra:EmptyResult"
                               else b' {bkPending=M.insertWith (flip (++)) (enCost en) [en] (bkPending b')}
    -- ---- top-down bidirectional constraint-guided synthesis
    querySubBank maxC tc bank=
      let pool=case (tcRequiredKind tc,tcRequiredSig tc) of
                 (Just kd,Just sig)->M.findWithDefault [] (kd,sig) (bkBySig bank)
                 (_,Just sig)->M.findWithDefault [] sig (bkByFrame bank)
                 _->bkAll bank
      in [en | en<-pool, enCost en<=maxC, taskSatisfies tc (enKind en) (enVal en)]
    synthUpTo cv maxC tc bank
      | maxC<=0 || bkTrunc bank || not (taskConsistent tc) = (bank,[])
      | maxC<=buCap =
          let bank1=ensureSubBank cv maxC bank
          in if bkTrunc bank1 then (bank1,[]) else (bank1,querySubBank maxC tc bank1)
      | otherwise =
          let bank1=ensureSubBank cv buCap bank
              baseMatches=if bkTrunc bank1 then [] else querySubBank buCap tc bank1
              (bank2,highMatches)=foldl' (\(b,acc) c->if bkTrunc b then (b,acc) else let (b',es)=synthExact cv c tc b in (b',acc++es)) (bank1,[]) [buCap+1..maxC]
          in (bank2,baseMatches++highMatches)
    goalKey k tc=(k,tcPerCase tc,tcUnassigned tc,tcRequiredKind tc,tcRequiredSig tc,tcAllowCanvasPart tc,tcHasBefore tc)
    synthExact cv k tc bank
      | k<=0 || bkTrunc bank || not (taskConsistent tc) = (bank,[])
      | Just cached<-M.lookup (goalKey k tc) (bkMemo bank) = (bank,cached)
      | otherwise =
          let bank1=finalizeAtomsUpTo k bank
          in if bkTrunc bank1 then (bank1,[])
             else
               let atomMatches=[en | en<-M.findWithDefault [] k (bkAtomsByTier bank1), taskSatisfies tc (enKind en) (enVal en)]
                   (bank2,frameMatches)=
                     if k<2 || not (canBeFrame tc) then (bank1,[])
                     else let (b',as)=synthExact cv (k-1) (propagateFrame tc) bank1
                          in foldl' (tryBidCombo cv k tc) (b',[]) [(HFrame (enExpr a),a,a) | a<-as, totalOrder || not (isFrame (enExpr a))]
                   (bank3,unionMatches)=
                     if k<3 || bkTrunc bank2 then (bank2,[])
                     else let (b',as)=synthUpTo cv (k-2) (propagateUnionOperand tc) bank2
                          in foldl' (synthUnionWith cv k tc) (b',[]) as
                   (bank4,diffMatches)=
                     if k<3 || bkTrunc bank3 then (bank3,[])
                     else let (b',as)=synthUpTo cv (k-2) (propagateDiffLeft tc) bank3
                          in foldl' (synthDiffWith cv k tc) (b',[]) as
                   (bank5,mulMatches)=
                     if not (fcMul cfg) || k<3 || bkTrunc bank4 || not (mulKindOk tc) then (bank4,[])
                     else let (b',bs)=synthUpTo cv (k-2) (propagateMulRight tc) bank4
                          in foldl' (synthMulWith cv k tc) (b',[]) bs
                   allMatches=atomMatches++reverse frameMatches++reverse unionMatches++reverse diffMatches++reverse mulMatches
                   (deduped,oeAdded)=dedupeGoal allMatches
                   bank6=bank5 {bkOE=bkOE bank5+(if totalOrder then 0 else oeAdded),bkMemo=if bkTrunc bank5 then bkMemo bank5 else M.insert (goalKey k tc) deduped (bkMemo bank5)}
               in (bank6,deduped)
    mulKindOk tc=case tcRequiredKind tc of Nothing->True; Just KFree->True; _->False
    exprCost b expr=shapeSharedCost expr+interpretationCost (bkCShape b) expr
    synthUnionWith cv k tc (b,acc) a
      | bkTrunc b = (b,acc)
      | otherwise = case propagateUnionRight tc (enKind a) (enSig a) (enVal a) of
          Nothing->(b,acc)
          Just tcR->
            let (b1,bs)=synthUpTo cv (k-2) tcR b
                unionPairs=[(expr,a,r) | r<-bs, enCost a+enCost r+1>=k, totalOrder || (enExpr a<enExpr r), let expr=HUnion (enExpr a) (enExpr r), exprCost b1 expr==k]
            in foldl' (tryBidCombo cv k tc) (b1,acc) unionPairs
    synthDiffWith cv k tc (b,acc) a
      | bkTrunc b = (b,acc)
      | otherwise = case propagateDiffRight tc (enKind a) (enSig a) (enVal a) of
          Nothing->(b,acc)
          Just tcR->
            let (b1,bs)=synthUpTo cv (k-2) tcR b
                diffPairs=[(expr,a,r) | r<-bs, enCost a+enCost r+1>=k, totalOrder || enExpr a/=enExpr r, let expr=HDiff (enExpr a) (enExpr r), exprCost b1 expr==k]
            in foldl' (tryBidCombo cv k tc) (b1,acc) diffPairs
    synthMulWith cv k tc (b,acc) r
      | bkTrunc b = (b,acc)
      | otherwise = case propagateMulLeft tc (enVal r) of
          Nothing->(b,acc)
          Just tcL->
            let (b1,as)=synthUpTo cv (k-2) tcL b
                mulPairs=[(expr,a,r) | a<-as, enCost a+enCost r+1>=k, let expr=HMul (enExpr a) (enExpr r), exprCost b1 expr==k]
            in foldl' (tryBidCombo cv k tc) (b1,acc) mulPairs
    tryBidCombo cv targetK tc (b,acc) (expr,l,r)
      | bkTrunc b = (b,acc)
      | bkCombos b>=fcComboBudget cfg = (b {bkTrunc=True},acc)
      | bkWork b>=bkLimit b = (b {bkTrunc=True,bkWorkCut=True},acc)
      | otherwise =
          let b'=b {bkCombos=bkCombos b+1,bkWork=bkWork b+sum [either (const 1) (\(w,h,_)->1+w*h `div` 64) v | v<-concat (enVal l)]}
              rej k=(b' {bkRej=M.insertWith (+) k 1 (bkRej b')},acc)
          in case comboVal expr (enVal l) (enVal r) of
               Left k->rej k
               Right val->
                 let en=mkEntryB b' expr val
                 in if enCost en/=targetK then (b',acc)
                    else case frameOk cv en of
                      Left k->rej k
                      Right _->
                        if not totalOrder && all (all (either (const False) (\(_,_,c)->IS.null c))) val then rej "algebra:EmptyResult"
                        else if taskSatisfies tc (enKind en) val then (b',en:acc)
                        else (b',acc)
    dedupeGoal xs=
      let (kept,oe,_)=foldl' (\(acc,o,sn) en->let key=if totalOrder then (enKind en,[],Just (enExpr en)) else (enKind en,enVal en,Nothing) in if S.member key sn then (acc,o+1,sn) else (en:acc,o,S.insert key sn)) ([],0::Int,S.empty) xs
      in (reverse kept,oe)
    mkEntryB b expr val=let cs=interpretationCost (bkCShape b) expr in Entry expr (shapeSharedCost expr+cs) cs val (shapeKind expr) (sigOf val)
    -- values of a combination (the interpreter's semantics on frames); Left = rejection kind
    comboVal expr lv rv=case expr of
      HFrame _->Right (mapVal (\(w,h,_)->Right (w,h,IS.fromList [y*64+x | x<-[0..w-1], y<-[0..h-1]])) lv)
      HUnion _ _->binop (\(w1,h1,a) (w2,h2,c)->if (w1,h1)/=(w2,h2) then Left "FrameMismatch" else Right (w1,h1,IS.union a c)) "algebra:RedundantUnion"
      HDiff _ _->binop (\(w1,h1,a) (w2,h2,c)->if (w1,h1)/=(w2,h2) then Left "FrameMismatch" else Right (w1,h1,IS.difference a c)) "algebra:RedundantDiff"
      HMul _ _->let v=zipVal (\(w1,h1,a) (w2,h2,c)->if w1*w2>30 || h1*h2>30 then Left "MulFrameOver30" else Right (w1*w2,h1*h2,IS.fromList [(j*h2+vv)*64+i*w2+u | k1<-IS.toList a, let (j,i)=k1 `divMod` 64, k2<-IS.toList c, let (vv,u)=k2 `divMod` 64])) lv rv
                    identity=all (all id) (zipWith (zipWith (\x y->unitShape x || unitShape y)) lv rv)
                in if not totalOrder && identity then Left "algebra:MulIdentity"
                   else if any (any (either (=="MulFrameOver30") (const False))) v then Left "algebra:MulFrameOver30" else Right v
      _->Left "type:NotACombination"
      where binop f redundantKey=
              let v=zipVal f lv rv
              in if any (any (either (=="FrameMismatch") (const False))) v then Left "type:FrameMismatch"
                 else if not totalOrder && (v==lv || v==rv) then Left redundantKey else Right v
    unitShape x=case x of Right (1,1,c)->IS.size c==1; _->False
    -- ---- the main loop
    programFor sk en=F1Program (skCanvas sk) (skBase sk) (scExpr (scopeArr M.! skScope sk)) (enExpr en) (skColour sk) (skPos sk)
    generatorBound sk k
      | totalOrder=completionLowerBound (F1Program (skCanvas sk) (skBase sk) (scExpr (scopeArr M.! skScope sk)) (HRect (ILit 1) (ILit 1)) (skColour sk) (skPos sk)) k
      | otherwise=skCost sk+k
    initQueue=S.fromList [ (generatorBound s 1,i,i,1) | fcMaxShapeCost cfg>=1,(i,s)<-M.toList skels ]
    st0=St initQueue M.empty 0 0 [] M.empty M.empty [] [] Nothing [] 0 M.empty 0
    globalWork st=stWork st+sum (map bkWork (M.elems (stBanks st)))
    frontier st=case [p | Just (p,_,_,_)<-[S.lookupMin (stQueue st)]]++[p | Just ((p,_,_),_)<-[M.lookupMin (stReady st)]] of
      []->Nothing
      ps->Just (minimum ps)
    incumbent st=case stFits st of []->Nothing; fs->Just (minimum [t | (_,_,_,t)<-fs])
    -- Equality is processed as well: display caps never stop certification or
    -- the search for a cheaper fit. All deferred shape layers remain queued.
    finished st=totalOrder && case (incumbent st,frontier st) of
      (Just _,Nothing)->True
      (Just u,Just lb)->lb>u
      _->False
    final=loop st0
    loop st
      | finished st = st
      | totalOrder && S.null (stQueue st) && M.null (stReady st) = st
      | stChecks st>=fcCheckBudget cfg = st {stTrunc="CheckBudget":stTrunc st}
      | stVerifs st>=fcProgramBudget cfg = st {stTrunc="VerificationBudget":stTrunc st}
      | globalWork st>=fcWorkBudget cfg = st {stTrunc="WorkBudget":stTrunc st}
      | totalOrder, Just (((cost,si,_),en),ready')<-M.minViewWithKey (stReady st)
        , maybe True (\(lb,_,_,_)->cost<=lb) (S.lookupMin (stQueue st))
        = loop (expand cost (skels M.! si) (st {stReady=ready'}) en)
      | otherwise = case S.minView (stQueue st) of
          Nothing->st
          Just ((pr,_,si,k),q')->
            case stFirst st of
              Just (_,_,fp) | not totalOrder && (pr>fp || length (stFits st)>=fcAlternatives cfg) -> st
              _->let sk=skels M.! si
                     key=(skScope sk,skCanvas sk)
                     bank0=M.findWithDefault (newBank (skScope sk) (skCanvas sk)) key (stBanks st)
                     others=globalWork st-(if M.member key (stBanks st) then bkWork bank0 else 0)
                     (bank,entries)=synthExact (skCanvas sk) k (skConstraint sk) (bank0 {bkLimit=fcWorkBudget cfg-others})
                     st1=st {stQueue=if k+1<=fcMaxShapeCost cfg then S.insert (generatorBound sk (k+1),si+1000000*(k+1),si,k+1) q' else q',stBanks=M.insert key bank (stBanks st)}
                     enqueue ready en=let cost=f1ProgramCostWithShape (programFor sk en) (enCShape en) in M.insert (cost,si,enExpr en) en ready
                 in loop (if totalOrder then st1 {stReady=foldl' enqueue (stReady st1) entries} else foldl' (expand pr sk) st1 entries)
    expand pr sk st en
      | stChecks st>=fcCheckBudget cfg || stVerifs st>=fcProgramBudget cfg || globalWork st>=fcWorkBudget cfg = st
      | not totalOrder && isJust (stFirst st) && length (stFits st)>=fcAlternatives cfg = st
      | not (kindCompatible (enKind en) (skPos sk)) = st {stRej=M.insertWith (+) "type:FramePositionKind" 1 (stRej st)}
      | otherwise =
          let i=stChecks st
              sc=scopeArr M.! skScope sk
              prog=F1Program (skCanvas sk) (skBase sk) (scExpr sc) (enExpr en) (skColour sk) (skPos sk)
              st'=st {stChecks=i+1,stWork=stWork st+length (concat (enVal en)),stLayers=M.insertWith (+) pr 1 (stLayers st),stVisit=if length (stVisit st)<48 then (i,pr,f1Text prog):stVisit st else stVisit st}
              rej k why=st' {stRej=M.insertWith (+) k 1 (stRej st'),stSamples=if length (stSamples st')<24 then (k,f1Text prog++" :: "++why):stSamples st' else stSamples st'}
          in case checkCandidate sk sc en of
               Left (k,why)->rej k why
               Right ()->
                 let st2=st' {stVerifs=stVerifs st'+1}
                     exact=and [either (const False) ((==y) . f1Grid) (runF1Env env prog) | (env,(_,y))<-zip envs pairs]
                 in if not exact then st2 {stRej=M.insertWith (+) "verify:CheckPassedButRenderDiffers" 1 (stRej st2)}
                    else let total=f1ProgramCostWithShape prog (enCShape en)
                             allFits=(i,pr,prog,total):stFits st2
                             retained=if totalOrder then take (max 1 (fcAlternatives cfg)) (sortOn (\(j,_,_,t)->(t,j)) allFits) else allFits
                         in st2 {stFits=retained,stFitsOmitted=stFitsOmitted st2+length allFits-length retained,stFirst=case stFirst st2 of Nothing->Just (i,stVerifs st2,pr); x->x}
    kindCompatible kd pos=case kd of
      KCanvas->pos==(COrigin,COrigin)
      KPart->pos==(COrigin,COrigin)
      _->True
    -- per-binding output necessary conditions; passing them is equivalent to exactness under the interpreter's semantics
    checkCandidate sk sc en=
      let perCase=[ caseCheck j env bsj vs cs om dm req | (j,env,bsj,vs,cs,om,dm,req)<-zip8 [0::Int ..] envs (scBinds sc) (enVal en) (skColours sk) outMaps outDims (skRequired sk) ]
      in case lefts perCase of (e:_)->Left e; []->Right ()
      where
        caseCheck _ env bsj vs cs om (Dimensions w h) req=do
          painted<-fmap S.unions (mapM (\(b,v,c)->bindCheck env b v c om w h) (zip3 bsj vs cs))
          if req `S.isSubsetOf` painted then Right () else Left ("output:CoverageMissing",show (S.size (S.difference req painted))++" required cells unpainted")
        bindCheck env b v c om w h=case v of
          Left e->Left ("type:ShapeUndefined",e)
          Right (fw,fh,cells)->do
            if skCanvas sk==FLayerFrame && (fw,fh)/=(w,h) then Left ("output:CanvasDims",show (fw,fh)++" vs "++show (w,h)) else Right ()
            x<-either (\e->Left ("type:CoordUndefined",errorText e)) Right (evalCoord env b AX fw (fst (skPos sk)))
            y<-either (\e->Left ("type:CoordUndefined",errorText e)) Right (evalCoord env b AY fh (snd (skPos sk)))
            let absL=[Coord (k `mod` 64+x) (k `div` 64+y) | k<-IS.toList cells]
            if all (\p->M.lookup p om==Just c) absL then Right (S.fromList absL) else Left ("output:PaintMismatch","painted cells disagree with the output colour")
    -- ---- result
    fitsSorted=sortOn (\(i,_,_,t)->(t,i)) (stFits final)
    banksF=M.elems (stBanks final)
    bankTrunc=any bkTrunc banksF
    truncReasons=nub (stTrunc final++["WorkBudget" | any bkWorkCut banksF]++["BankBudget" | any (\b->bkTrunc b && not (bkWorkCut b)) banksF])
    status | not (null fitsSorted) = F1TrainExact
           | not (null truncReasons) = F1Truncated
           | otherwise = F1NoFit
    bestFit=case fitsSorted of ((_,_,p,t):_)->Just (p,t); []->Nothing
    rejAll=M.unionsWith (+) ([stRej final,skelRejects]++[bkRej b | b<-banksF]++[M.singleton "algebra:OEMerged" (sum (map bkOE banksF)) | any ((>0) . bkOE) banksF])
    result=(emptyResult cfg n status reason)
      { frProgram=fmap fst bestFit, frCost=fmap snd bestFit, frShapeCost=fmap (\(p,t)->t-f1Cost p) bestFit
      , frFits=[(i,p,t) | (i,_,p,t)<-fitsSorted], frLayers=stLayers final, frChecks=stChecks final, frVerifications=stVerifs final
      , frFirstFitCheck=fmap (\(a,_,_)->a) (stFirst final), frFirstFitVerif=fmap (\(_,b,_)->b) (stFirst final), frFirstFitPriority=fmap (\(_,_,c)->c) (stFirst final)
      , frRejections=rejAll, frSkeletons=M.size skels, frSkeletonsRejected=sum (M.elems skelRejects), frScopes=length scopes, frScopesAvailable=length scopesAvail
      , frAtoms=sum [length (atomsFor sc) | sc<-scopes], frBankEntries=sum (map bkEntries banksF), frCombos=sum (map bkCombos banksF), frOEMerged=sum (map bkOE banksF)
      , frGated=gatedTotal+sum [M.findWithDefault 0 "type:AtomGated" (bkRej b) | b<-banksF], frMergedEquivalent=mergedTotal
      , frTruncReasons=truncReasons, frShape=shapeStats {ssNonMinRequests=fst nonMin,ssNonMinSuccesses=snd nonMin}, frViews=views
      , frVisit=reverse (stVisit final), frSamples=reverse (stSamples final), frWork=globalWork final
      , frSearchStatus=searchStatus,frOptimal=optimal,frFrontierBound=if totalOrder && not bankTrunc then frontier final else Nothing
      , frObservationalAliases=sum (map bkAliases banksF),frFitsOmitted=stFitsOmitted final
      , frRelationQueries=relationQueries,frRelationRejected=relationQueries-sum [length (relatedFor sc) | sc<-scopes] }
    relationQueries=length [() | fcReferents cfg,sc<-scopes,scExpr sc/=Once,_role<-[minBound..maxBound :: ObjectRole]]
    optimal=totalOrder && null truncReasons && isJust bestFit && finished final
    searchStatus | not totalOrder = "LegacyHeuristic"
                 | not (null truncReasons) = "Truncated"
                 | optimal = "OptimalInDeclaredUniverse"
                 | S.null (stQueue final) && M.null (stReady final) = "Exhausted"
                 | otherwise = "Uncertified"
    reason=case bestFit of
      Just (p,t)->"complete F1 program (C(H) = "++show t++") renders every training output after "++show (stChecks final)++" checked candidates and "++show (stVerifs final)++" verifications: "++f1Text p
      Nothing->if null truncReasons then "the cost-ordered queue was exhausted inside the bounded grammar (shape cost <= "++show (fcMaxShapeCost cfg)++", "++show (length scopes)++" scopes, "++show (M.size skels)++" skeletons) without a fit"
               else "budget cut before a fit ("++unwords truncReasons++"; "++show (stChecks final)++" checks, "++show (stVerifs final)++" verifications)"

-- ---------------------------------------------------------------- helpers

dedupeBy :: Ord k => (a -> k) -> [a] -> [a]
dedupeBy key=go S.empty
  where go _ []=[]
        go seen (x:xs)=let k=key x in if S.member k seen then go seen xs else x:go (S.insert k seen) xs

partitionWith :: (a -> Either b c) -> [a] -> ([c],[b])
partitionWith f xs=([c | Right c<-map f xs],[b | Left b<-map f xs])

mapVal :: (ShapeB -> Either String ShapeB) -> Val -> Val
mapVal f=map (map (>>= f))
zipVal :: (ShapeB -> ShapeB -> Either String ShapeB) -> Val -> Val -> Val
zipVal f=zipWith (zipWith (\a b->do x<-a; y<-b; f x y))
packV :: ShapeV -> ShapeB
packV (w,h,ps)=(w,h,IS.fromList [y*64+x | Coord x y<-S.toList ps])
-- bounding-box dimensions of packed cells
boxDimsB :: IS.IntSet -> (Int,Int)
boxDimsB c | IS.null c = (0,0)
           | otherwise = let (x0,x1)=IS.foldl' (\(a,b) k->let x=k `mod` 64 in (min a x,max b x)) (maxBound,minBound) c
                         in (x1-x0+1,IS.findMax c `div` 64-IS.findMin c `div` 64+1)
sigOf :: Val -> Sig
sigOf=map (map (either (const (-1,-1)) (\(w,h,_)->(w,h))))

-- does a shape expression mention the scope variable?
usesVar :: ShapeE -> Bool
usesVar e=case e of
  HObj o->obj o; HInCanvas o->obj o; HNode _ o _->obj o; HRowBand o->obj o; HColBand o->obj o
  HSet _->False; HPart _ _->False; HRect a b->int a || int b; HDiag a _->int a; HFrame a->usesVar a
  HUnion a b->usesVar a || usesVar b; HDiff a b->usesVar a || usesVar b; HMul a b->usesVar a || usesVar b
  where obj o=case o of OVar->True; ORelated _ anchor->obj anchor; _->False
        int i=case i of IWidth o->obj o; IHeight o->obj o; _->False

isNode :: ShapeE -> Bool
isNode e=case e of HNode{}->True; _->False
nodeSubterms :: ShapeE -> [ShapeE]
nodeSubterms e=nub (go e)
  where go x=case x of
          HNode{}->[x]; HFrame a->go a; HUnion a b->go a++go b; HDiff a b->go a++go b; HMul a b->go a++go b; _->[]

zip8 :: [a] -> [b] -> [c] -> [d] -> [e] -> [f] -> [g] -> [h] -> [(a,b,c,d,e,f,g,h)]
zip8 (a:as) (b:bs) (c:cs) (d:ds) (e:es) (f:fs) (g:gs) (h:hs)=(a,b,c,d,e,f,g,h):zip8 as bs cs ds es fs gs hs
zip8 _ _ _ _ _ _ _ _=[]

_unusedF1 :: ()
_unusedF1=let _=(mapMaybe :: (Int->Maybe Int)->[Int]->[Int],fromMaybe (0::Int),rights :: [Either Int Int]->[Int],undefined :: PixelSet) in ()

-- ---------------------------------------------------------------- metrics / JSON

f1MetricNames :: [String]
f1MetricNames=words "f1_attempted f1_status_code f1_train_exact f1_work f1_checks f1_verifications f1_first_fit_check f1_first_fit_verifications f1_first_fit_priority f1_cost f1_shape_cost f1_alternatives f1_rej_type f1_rej_algebra f1_rej_output f1_truncated f1_skeletons f1_skeletons_rejected f1_scopes f1_atoms f1_bank_entries f1_combos f1_oe_merged f1_gated f1_merged_equivalent f1_shape_masks f1_shape_minimal_asts f1_shape_tied_masks f1_shape_above_budget f1_nonmin_requests f1_nonmin_successes f1_uses_mul f1_uses_mono8 f1_uses_node f1_scope_kind f1_selected_after_old_failure f1_old_paths_skipped"

f1Metrics :: F1Result -> [(String,Int)]
f1Metrics r=
  let rej pfx=sum [v | (k,v)<-M.toList (frRejections r), take (length pfx) k==pfx, k/="algebra:OEMerged"]
      txt=maybe "" f1Text (frProgram r)
      has s=if s `isIn` txt then 1 else 0
      ss=frShape r
  in [("f1_attempted",1),("f1_status_code",f1StatusCode (frStatus r)),("f1_train_exact",if frStatus r==F1TrainExact then 1 else 0)
     ,("f1_work",frWork r),("f1_checks",frChecks r),("f1_verifications",frVerifications r),("f1_first_fit_check",maybe (-1) id (frFirstFitCheck r)),("f1_first_fit_verifications",maybe (-1) id (frFirstFitVerif r))
     ,("f1_first_fit_priority",maybe (-1) id (frFirstFitPriority r)),("f1_cost",maybe (-1) id (frCost r)),("f1_shape_cost",maybe (-1) id (frShapeCost r)),("f1_alternatives",length (frFits r))
     ,("f1_rej_type",rej "type:"),("f1_rej_algebra",rej "algebra:"),("f1_rej_output",rej "output:"),("f1_truncated",if frStatus r==F1Truncated || (fcTotalCost (frConfig r) && not (null (frTruncReasons r))) then 1 else 0)
     ,("f1_skeletons",frSkeletons r),("f1_skeletons_rejected",frSkeletonsRejected r),("f1_scopes",frScopes r),("f1_atoms",frAtoms r),("f1_bank_entries",frBankEntries r),("f1_combos",frCombos r)
     ,("f1_oe_merged",frOEMerged r),("f1_gated",frGated r),("f1_merged_equivalent",frMergedEquivalent r)
     ,("f1_shape_masks",ssMasks ss),("f1_shape_minimal_asts",ssASTs ss),("f1_shape_tied_masks",ssTiedMasks ss),("f1_shape_above_budget",ssAboveBudget ss)
     ,("f1_nonmin_requests",ssNonMinRequests ss),("f1_nonmin_successes",ssNonMinSuccesses ss)
     ,("f1_uses_mul",has "Mul("),("f1_uses_mono8",has "/8"),("f1_uses_node",if any (`isIn` txt) ["Subtrahend(","Minuend(","LeftFactor(","RightFactor(","UnionOverlap("] then 1 else 0)
     ,("f1_scope_kind",case frProgram r of Nothing->0; Just p->case fpScope p of Once->1; With _->2; MapEach _->3)]
  where isIn a b=any (\t->take (length a) t==a) (tails' b)
        tails' s=case s of []->[[]]; (_:xs)->s:tails' xs

f1ResultJSON :: [(Grid,Grid)] -> F1Result -> String
f1ResultJSON pairs r=jobj
  [("status",jstr (f1StatusText (frStatus r))),("reason",jstr (frReason r)),("prediction_ready",jbool (frStatus r==F1TrainExact))
  ,("search_status",jstr (frSearchStatus r)),("optimal_in_declared_universe",jbool (frOptimal r))
  ,("frontier_lower_bound",jmaybe show (frFrontierBound r))
  ,("cost_gap",jmaybe show (if frOptimal r then Just 0 else do u<-frCost r; b<-frFrontierBound r; pure (max 0 (u-b))))
  ,("cost_model",jstr "shared program description + structural interpretation penalty (maximum leaves over training bindings)")
  ,("ordering",jstr (if fcTotalCost c then "exact complete-program cost; deferred generators use admissible lower bounds" else "legacy skeleton-tree plus shape-tier heuristic"))
  ,("observational_aliases_retained",show (frObservationalAliases r)),("fits_omitted_from_display",show (frFitsOmitted r))
  ,("relational_queries_offered",show (frRelationQueries r)),("relational_queries_rejected_on_inputs",show (frRelationRejected r))
  ,("description_cost",jmaybe (show . f1Cost) (frProgram r)),("structural_penalty",jmaybe show (frShapeCost r))
  ,("program",jmaybe f1JSON (frProgram r)),("program_text",jmaybe jstr (fmap f1Text (frProgram r)))
  ,("cost_total",jmaybe show (frCost r)),("cost_shape",jmaybe show (frShapeCost r)),("cost_program_shared",jmaybe (show . f1Cost) (frProgram r)),("cost_program_tree",jmaybe (show . f1TreeCost) (frProgram r))
  ,("alternatives",jarr [jobj [("check_index",show i),("cost_total",show t),("text",jstr (f1Text p))] | (i,p,t)<-frFits r])
  ,("expanded_per_cost_layer",jobj [(show k,show v) | (k,v)<-M.toList (frLayers r)])
  ,("checks",show (frChecks r)),("verifications",show (frVerifications r)),("work_units",show (frWork r)),("first_fit_check",jmaybe show (frFirstFitCheck r)),("first_fit_verifications",jmaybe show (frFirstFitVerif r)),("first_fit_priority",jmaybe show (frFirstFitPriority r))
  ,("rejections",jobj [(k,show v) | (k,v)<-M.toList (frRejections r)])
  ,("skeletons",show (frSkeletons r)),("skeletons_rejected",show (frSkeletonsRejected r)),("scopes",show (frScopes r)),("scopes_available",show (frScopesAvailable r)),("atoms",show (frAtoms r))
  ,("bank_entries",show (frBankEntries r)),("combinations",show (frCombos r)),("oe_merged",show (frOEMerged r)),("features_gated",show (frGated r)),("equivalent_features_merged",show (frMergedEquivalent r))
  ,("truncation_reasons",jarr (map jstr (frTruncReasons r))),("views",jarr [jstr (f1ViewText v) | v<-frViews r])
  ,("shape_algebra",shapeStatsJSON (frShape r))
  ,("visit_order",jarr [jobj [("check_index",show i),("priority",show p),("text",jstr t)] | (i,p,t)<-frVisit r])
  ,("reject_samples",jarr [jobj [("kind",jstr k),("detail",jstr d)] | (k,d)<-frSamples r])
  ,("witness",case frProgram r of
      Nothing->"[]"
      Just p->jarr [ case runF1 p x of
                       Left e->jobj [("pair_index",show j),("error",jstr (errorText e)),("exact",jbool False)]
                       Right ex->jobj [("pair_index",show j),("bindings",show (length (f1Bindings ex))),("painted_cells",show (M.size (f1Painted ex))),("canvas",jarr [show (gridWidth (f1Canvas ex)),show (gridHeight (f1Canvas ex))]),("exact",jbool (f1Grid ex==y))]
                   | (j,(x,y))<-zip [0::Int ..] pairs ])
  ,("config",jobj [("mode",jstr (show (fcMode c))),("total_cost",jbool (fcTotalCost c)),("relational_referents",jbool (fcReferents c)),("only",jbool (fcOnly c)),("mono8",jbool (fcMono8 c)),("mul",jbool (fcMul c)),("activation",jbool (fcActivation c)),("refinement",jbool (fcRefinement c)),("on_demand",jbool (fcOnDemand c))
     ,("max_shape_cost",show (fcMaxShapeCost c)),("program_budget",show (fcProgramBudget c)),("check_budget",show (fcCheckBudget c)),("combo_budget",show (fcComboBudget c)),("bank_budget",show (fcBankBudget c)),("work_budget",show (fcWorkBudget c)),("max_scopes",show (fcMaxScopes c)),("alternatives",show (fcAlternatives c))])
  ,("cases",show (frCases r))
  ,("exhaustiveness",jstr (if frSearchStatus r=="Truncated" then "ProvenNotExhausted" else case frStatus r of F1NoFit->"ProvenExhausted(bounded F1 grammar: generated scope/atom prefixes, shape cost <= max_shape_cost, single Paint layer)"; F1Truncated->"ProvenNotExhausted"; _->"Unknown"))
  ,("note",jstr "the frozen program reads one input grid; output dims, colours and cells were search constraints only")]
  where c=frConfig r

shapeStatsJSON :: ShapeStats -> String
shapeStatsJSON s=jobj [("distinct_masks",show (ssMasks s)),("minimal_in_universe",show (ssMinimal s)),("bounded_best",show (ssBoundedBest s)),("above_budget",show (ssAboveBudget s))
  ,("too_large",show (ssTooLarge s)),("masks_with_tied_minimal_asts",show (ssTiedMasks s)),("minimal_asts_total",show (ssASTs s)),("min_leaves_histogram",jobj [(show k,show v) | (k,v)<-M.toList (ssLeafHist s)])
  ,("root_forms",jobj [(k,show v) | (k,v)<-M.toList (ssRootForms s)]),("work",show (ssWork s)),("mono8_masks",show (ssMono8Masks s))
  ,("non_minimal_requests",show (ssNonMinRequests s)),("non_minimal_successes",show (ssNonMinSuccesses s))
  ,("samples",jarr [jobj [("dims",jstr a),("asts",jstr b)] | (a,b)<-ssSamples s]),("version",jstr shapeAlgVersion)]
