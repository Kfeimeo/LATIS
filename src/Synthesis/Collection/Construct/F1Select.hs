-- LATIS Stage F1: generalisation-aware selection among train-exact candidates.
--
-- The search orders complete programs by C(H) = description cost + structural
-- penalty.  Two programs of the same cost can generalise very differently (a
-- part mask that happens to equal a rectangle on the training sizes, a
-- selector that is unique only by accident, an operator that never changes a
-- value on the training inputs).  This module keeps SEVERAL train-exact
-- candidates and ranks them with evidence that the cost does not see:
--
--   description cost          C(H), as reported by the search
--   applicability             does the candidate execute on the query inputs at all
--                             (inputs only: no query output is ever read); and, read off the
--                             syntax, how many conditions on SIZES it needs to execute (a
--                             canvas divisible into n parts, an odd extent for a centre,
--                             equal extents of concatenated frames, ...)
--   coincident literals       a numeric literal that equals the width (or the height) of the
--                             bound object in EVERY training binding: an input-derived reading
--                             of the same number exists, the constant may be an accident
--   parameter dependence      numeric literals vs. input-derived parameters, and whether a
--                             derived parameter actually VARIES over the training bindings
--                             (a derived parameter that is constant on the training data is
--                             not distinguished from a literal by the data)
--   structural support        operators that change no value on any training binding
--                             (unsupported), or only in some training cases (uneven)
--   prediction agreement      candidates are grouped by their predicted outputs on the
--                             query inputs; a group is weighted by the number of distinct
--                             STRUCTURAL FAMILIES in it, so near-duplicate structures
--                             (same program up to the view / connectivity / interpretation
--                             hypothesis and normal form) vote once
--   leave-one-out             optional: for every training pair, search on the others and
--                             record whether the candidate is still selected and whether the
--                             fold's program predicts the held-out pair
--
-- Nothing here is fitted: the weights are declared priors (defaultSelectWeights)
-- and every feature is reported next to the decision.  The ranking is
-- lexicographic:  query errors, leave-one-out support, family votes of the
-- prediction group, penalised cost, cost, search order.
module Synthesis.Collection.Construct.F1Select
  ( Candidate(..), candidatesOf
  , CandidateFeatures(..), candidateFeatures
  , familyOf
  , PredictionGroup(..), SelectWeights(..), defaultSelectWeights, penalisedCost
  , Selection(..), Ranked(..), selectF1, selectionJSON, applySelection, selectResult
  , LooReport(..), leaveOneOut, looJSON
  ) where

import Latent.Grid
import Synthesis.Collection.Geometry.View (ViewId(..))
import Synthesis.Collection.Construct.Types
import Synthesis.Collection.Construct.F1Lang
import Synthesis.Collection.Construct.F1Search (F1Config(..), F1Result(..), F1Status(..), f1ResultScene, searchF1)
import Synthesis.Collection.Diagnostics (jstr, jobj, jarr, jbool, jmaybe)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Data.List (sortOn, nub)
import Data.Either (isLeft)

-- ---------------------------------------------------------------- candidates

data Candidate = Candidate { cdScene :: F1Scene, cdCost :: Int, cdIndex :: Int } deriving (Eq,Show)

-- every retained train-exact hypothesis of a search result (one-layer programs and multi-layer scenes)
candidatesOf :: F1Result -> [Candidate]
candidatesOf r=zipWith (\i (sc,t)->Candidate sc t i) [0..]
  ([(sceneOfProgram p,t) | (_,p,t)<-frFits r]++[(sc,t) | (sc,t)<-frSceneFits r])

-- ---------------------------------------------------------------- features

data CandidateFeatures = CandidateFeatures
  { cfCost :: Int
  , cfLayers :: Int
  , cfLiteralInts :: Int          -- numeric literals with |n| >= 2, and Part (n, i) splits
  , cfCoincidentLiterals :: Int   -- literals (|n| >= 2) equal to the bound object's width or height in every training binding
  , cfLiteralColours :: Int       -- literal paint / base colours
  , cfDerivedVarying :: Int       -- input-derived parameters taking >= 2 values over the training bindings
  , cfDerivedConstant :: Int      -- input-derived parameters constant over the training bindings
  , cfConditions :: [String]      -- applicability conditions read off the syntax
  , cfSizeConditions :: Int       -- ... those that constrain sizes (the others are selection-uniqueness conditions)
  , cfOperators :: Int            -- shape operators evaluated on the training bindings
  , cfUnsupportedOps :: Int       -- operators that change no value on ANY training binding
  , cfUnevenOps :: Int            -- operators effective in some training cases but not in all
  , cfVacuousLayers :: Int        -- layers that paint no cell in some training case
  , cfTrainErrors :: Int          -- training inputs on which the candidate does not execute (0 for a fit)
  } deriving (Eq,Show)

-- the per-layer bindings of one input (the interpreter's scope semantics)
layerBindings :: F1Env -> F1Layer -> Either ConstructError [Maybe Binding]
layerBindings env l=case flScope l of
  Once->Right [Nothing]
  With o->do (v,x)<-evalObjF1 env Nothing o; Right [Just (Binding v x)]
  MapEach st->do (v,_,os)<-evalSetF1 env st; Right [Just (Binding v o) | o<-os]

subShapes :: ShapeE -> [ShapeE]
subShapes s=s:case s of
  HFrame a->subShapes a; HUnion a b->subShapes a++subShapes b; HDiff a b->subShapes a++subShapes b; HMul a b->subShapes a++subShapes b
  HTransform _ a->subShapes a; HTranslate _ _ a->subShapes a; HConcat _ a b->subShapes a++subShapes b; HIntersect a b->subShapes a++subShapes b
  _->[]

shapeInts :: ShapeE -> [IntE]
shapeInts s=concat [case x of HRect a b->[a,b]; HDiag a _->[a]; HTranslate a b _->[a,b]; _->[] | x<-subShapes s]

shapeParts :: ShapeE -> [PartE]
shapeParts s=[p | HPart _ p<-subShapes s]

isLiteralInt :: IntE -> Bool
isLiteralInt i=case i of ILit _->True; INeg j->isLiteralInt j; _->False
literalMagnitude :: IntE -> Int
literalMagnitude i=case i of ILit n->abs n; INeg j->literalMagnitude j; _->0

objsOfShape :: ShapeE -> [ObjE]
objsOfShape s=concat [case x of HObj o->[o]; HInCanvas o->[o]; HNode _ o _->[o]; HRowBand o->[o]; HColBand o->[o]; _->[] | x<-subShapes s]
              ++concat [case i of IWidth o->[o]; IHeight o->[o]; _->[] | i<-concatMap unNeg (shapeInts s)]
  where unNeg i=case i of INeg j->unNeg j; _->[i]
objsOfCoord :: CoordE -> [ObjE]
objsOfCoord c=case c of COrigin->[]; CKeep o->[o]; CMaxPt o->[o]; CCentre o->[o]; CAfter o->[o]; CBefore o->[o]
objsOfCol :: ColE -> [ObjE]
objsOfCol c=case c of CColourOf o->[o]; _->[]
selections :: ObjE -> [String]
selections o=case o of
  OVar->[]
  OUnique k _->["Unique["++(case k of 0->"TheOnly"; 1->"LargestArea"; _->"SmallestArea")++"] selects exactly one object"]
  ORelated role a->(show role++" has exactly one match"):selections a

-- does the operator at the root of `s` change a value for this binding?  Nothing = not an operator / undefined
effective :: F1Env -> Maybe Binding -> ShapeE -> Maybe Bool
effective env b s=case s of
  HUnion l r->bin l r (\v a c->v/=a && v/=c)
  HIntersect l r->bin l r (\v a c->v/=a && v/=c)
  HDiff l r->bin l r (\v a _->v/=a)
  HMul l r->bin l r (\_ a c->not (unit a) && not (unit c))
  HFrame a->un a
  HTransform _ a->un a
  HTranslate _ _ a->un a
  _->Nothing
  where
    ev=either (const Nothing) Just . evalShapeF1 env b
    unit (w,h,cells)=w==1 && h==1 && S.size cells==1
    bin l r f=do v<-ev s; a<-ev l; c<-ev r; Just (f v a c)
    un a=do v<-ev s; x<-ev a; Just (v/=x)

candidateFeatures :: [Grid] -> Candidate -> CandidateFeatures
candidateFeatures trainInputs (Candidate sc cost _)=
  let envs=map (f1Env Nothing) trainInputs
      layers=fsLayers sc
      -- (case index, env, binding) of every layer
      bound l=[(j,env,b) | (j,env)<-zip [0::Int ..] envs, Right bs<-[layerBindings env l], b<-bs]
      ints=[(l,i) | l<-layers, i<-shapeInts (flShape l)]
      litInts=[i | (_,i)<-ints, isLiteralInt i]
      attribute l a=[v | (_,env,b@(Just _))<-bound l, Right v<-[evalIntF1 env b a]]
      coincident l i=let n=literalMagnitude i
                         same a=let vs=attribute l a in not (null vs) && length vs==length (bound l) && all (==n) vs
                     in n>=2 && flScope l/=Once && (same (IWidth OVar) || same (IHeight OVar))
      derived=[(l,i) | (l,i)<-ints, not (isLiteralInt i)]
      values l i=nub [v | (_,env,b)<-bound l, Right v<-[evalIntF1 env b i]]
      derivedColours=[(l,flColour l) | l<-layers, not (null (objsOfCol (flColour l)))]
      colourValues l c=nub [v | (_,env,b)<-bound l, Right v<-[evalColF1 env b c]]
      varying=length [() | (l,i)<-derived, length (values l i)>=2]+length [() | (l,c)<-derivedColours, length (colourValues l c)>=2]
      constantD=length derived+length derivedColours-varying
      parts=concatMap (shapeParts . flShape) layers
      litColours=length [() | l<-layers, CLitF _<-[flColour l]]+(case fsBase sc of BBlank (CLitF _)->1; _->0)
      objs=concat [objsOfShape (flShape l)++objsOfCol (flColour l)++objsOfCoord (fst (flPos l))++objsOfCoord (snd (flPos l))++(case flScope l of With o->[o]; _->[]) | l<-layers]
      sizeConditions=nub
        (["canvas splits into "++show n++" parts along "++axisText ax | Part ax n _<-parts]
         ++["odd extent (unique centre)" | l<-layers, c<-[fst (flPos l),snd (flPos l)], CCentre _<-[c]]
         ++["equal cross extents of concatenated frames" | l<-layers, HConcat{}<-subShapes (flShape l)]
         ++["translated cells stay inside the frame" | l<-layers, HTranslate{}<-subShapes (flShape l)]
         ++["Mul frame within 30" | l<-layers, HMul{}<-subShapes (flShape l)])
      conditions=nub (concatMap selections objs++["output canvas = input canvas" | fsCanvas sc==FAsInput])++sizeConditions
      -- operator support: per operator node, the training cases in which it is effective for some binding
      opNodes=[(l,s) | l<-layers, s<-nub (subShapes (flShape l)), isOp s]
      support (l,s)=let per=[(j,e) | (j,env,b)<-bound l, Just e<-[effective env b s]]
                        cases=nub (map fst per)
                        effCases=nub [j | (j,True)<-per]
                    in (length cases,length effCases)
      supports=map support opNodes
      execs=[runF1SceneEnv env sc | env<-envs]
      vacuous=length [() | l<-layers
                         , or [ null [() | (j',env,b)<-bound l, j'==j, Right (_,_,cells)<-[evalShapeF1 env b (flShape l)], not (S.null cells)] | j<-[0..length envs-1] ] ]
  in CandidateFeatures
       { cfCost=cost, cfLayers=length layers
       , cfLiteralInts=length [() | i<-litInts, literalMagnitude i>=2]+length parts
       , cfCoincidentLiterals=length [() | (l,i)<-ints, isLiteralInt i, coincident l i]
       , cfLiteralColours=litColours
       , cfDerivedVarying=varying, cfDerivedConstant=constantD
       , cfConditions=conditions, cfSizeConditions=length sizeConditions
       , cfOperators=length opNodes
       , cfUnsupportedOps=length [() | (n,e)<-supports, n>0, e==0]
       , cfUnevenOps=length [() | (n,e)<-supports, e>0, e<n]
       , cfVacuousLayers=vacuous
       , cfTrainErrors=length (filter isLeft execs) }
  where
    isOp s=case s of HUnion{}->True; HDiff{}->True; HIntersect{}->True; HMul{}->True; HFrame{}->True; HTransform{}->True; HTranslate{}->True; _->False

-- ---------------------------------------------------------------- structural families

-- Two candidates of one family differ only in hypotheses that the selection should not
-- count twice: the background / connectivity view of their sets and backgrounds, the
-- node-interpretation flags, and the representation of the shape up to the exact
-- identities of the geometry normal form.  Literals, operators, selectors, colours and
-- positions are part of the family.
familyOf :: F1Scene -> F1Scene
familyOf (F1Scene cv b ls)=F1Scene cv (base b) (sortOn show (map layer ls))
  where
    unit=F1View LegacyView Mono4
    base x=case x of BBlank c->BBlank (col c); _->x
    layer (F1Layer sc sh c (px,py))=F1Layer (scope sc) (shape (normalizeShape sh)) (col c) (coord px,coord py)
    scope x=case x of Once->Once; With o->With (obj o); MapEach s->MapEach (set s)
    set s=case s of SObjects _->SObjects unit; SFilter p st->SFilter p (set st)
    obj o=case o of OVar->OVar; OUnique k s->OUnique k (set s); ORelated r a->ORelated r (obj a)
    int i=case i of ICount s->ICount (set s); INumColours s->INumColours (set s); IWidth o->IWidth (obj o); IHeight o->IHeight (obj o); INeg j->INeg (int j); ILit n->ILit n
    col c=case c of CColourOf o->CColourOf (obj o); CViewBg _->CViewBg unit; CLitF k->CLitF k
    coord c=case c of COrigin->COrigin; CKeep o->CKeep (obj o); CMaxPt o->CMaxPt (obj o); CCentre o->CCentre (obj o); CAfter o->CAfter (obj o); CBefore o->CBefore (obj o)
    interp ip=case ip of ExplicitInterp _ _ policy->ExplicitInterp True False policy; _->Interp True False
    shape s=case s of
      HObj o->HObj (obj o); HInCanvas o->HInCanvas (obj o); HSet st->HSet (set st); HPart st p->HPart (set st) p
      HNode k o ip->HNode k (obj o) (interp ip); HRect a c->HRect (int a) (int c); HDiag a d->HDiag (int a) d
      HFrame a->HFrame (shape a); HRowBand o->HRowBand (obj o); HColBand o->HColBand (obj o)
      HUnion a c->HUnion (shape a) (shape c); HDiff a c->HDiff (shape a) (shape c); HMul a c->HMul (shape a) (shape c)
      HTransform d a->HTransform d (shape a); HTranslate i j a->HTranslate (int i) (int j) (shape a)
      HConcat ax a c->HConcat ax (shape a) (shape c); HIntersect a c->HIntersect (shape a) (shape c)

-- ---------------------------------------------------------------- selection

-- Declared priors (never fitted).  The penalised cost adds, to C(H): `swUnsupported` per
-- operator that changes nothing on the training data, `swUneven` per operator that is
-- effective in some training cases only, `swLiteral` per numeric literal of magnitude >= 2
-- or Part split, `swConstantDerived` per derived parameter that never varies, and
-- `swVacuousLayer` per layer that paints nothing in some training case, `swCoincident`
-- per literal that equals an attribute of the bound object in every training binding, and
-- `swSizeCondition` per condition on sizes that the candidate needs in order to execute.
data SelectWeights = SelectWeights { swUnsupported :: Int, swUneven :: Int, swLiteral :: Int, swConstantDerived :: Int, swVacuousLayer :: Int, swCoincident :: Int, swSizeCondition :: Int } deriving (Eq,Show)
defaultSelectWeights :: SelectWeights
defaultSelectWeights=SelectWeights 2 1 1 0 2 2 1

penalisedCost :: SelectWeights -> CandidateFeatures -> Int
penalisedCost w f=cfCost f+swUnsupported w*cfUnsupportedOps f+swUneven w*cfUnevenOps f+swLiteral w*cfLiteralInts f
  +swConstantDerived w*cfDerivedConstant f+swVacuousLayer w*cfVacuousLayers f+swCoincident w*cfCoincidentLiterals f+swSizeCondition w*cfSizeConditions f

-- candidates with the same predictions on every query input (Nothing = the candidate does not execute there)
data PredictionGroup = PredictionGroup
  { pgPredictions :: [Maybe Grid], pgMembers :: [Int], pgFamilies :: Int, pgErrors :: Int } deriving (Eq,Show)

data Ranked = Ranked
  { rkCandidate :: Candidate, rkFeatures :: CandidateFeatures, rkPenalised :: Int
  , rkQueryErrors :: Int, rkGroup :: Int, rkGroupFamilies :: Int, rkLooSupport :: Maybe Int } deriving (Eq,Show)

data Selection = Selection
  { selChosen :: Maybe Ranked
  , selRanking :: [Ranked]                 -- best first
  , selGroups :: [PredictionGroup]         -- by family votes, descending
  , selAgreement :: Maybe Double           -- family votes of the chosen group / all family votes (Nothing without queries)
  , selUnanimous :: Bool                   -- every executable candidate predicts the same outputs
  , selWeights :: SelectWeights
  , selQueries :: Int } deriving (Eq,Show)

-- Rank train-exact candidates.  `queries` are INPUT grids only.
selectF1 :: SelectWeights -> [(Grid,Grid)] -> [Grid] -> Maybe LooReport -> [Candidate] -> Selection
selectF1 w train queries loo cands=
  let trainInputs=map fst train
      feats=[(c,candidateFeatures trainInputs c) | c<-cands]
      predict c=[either (const Nothing) Just (runF1SceneProgram (cdScene c) q) | q<-queries]
      preds=M.fromList [(cdIndex c,predict c) | c<-cands]
      groupsRaw=M.toList (M.fromListWith (flip (++)) [(preds M.! cdIndex c,[c]) | c<-cands])
      mkGroup (ps,ms)=PredictionGroup ps (map cdIndex ms) (length (nub (map (familyOf . cdScene) ms))) (length (filter (==Nothing) ps))
      groups=sortOn (\g->(pgErrors g,negate (pgFamilies g),pgMembers g)) (map mkGroup groupsRaw)
      groupOf c=head ([(gi,g) | (gi,g)<-zip [0::Int ..] groups, cdIndex c `elem` pgMembers g]++[(0,PredictionGroup [] [] 0 0)])
      looOf c=fmap (\r->M.findWithDefault 0 (cdScene c) (looSupport r)) loo
      ranked=[ Ranked c f (penalisedCost w f) (pgErrors g) gi (pgFamilies g) (looOf c) | (c,f)<-feats, let (gi,g)=groupOf c ]
      key r=( rkQueryErrors r
            , maybe 0 negate (rkLooSupport r)
            , if null queries then 0 else negate (rkGroupFamilies r)
            , rkPenalised r, cdCost (rkCandidate r), cdIndex (rkCandidate r) )
      ordered=sortOn key ranked
      allVotes=sum (map pgFamilies groups)
      chosen=case ordered of r:_->Just r; []->Nothing
      executable=[g | g<-groups, pgErrors g==0]
  in Selection
       { selChosen=chosen, selRanking=ordered, selGroups=groups
       , selAgreement=if null queries || allVotes==0 then Nothing else fmap (\r->fromIntegral (rkGroupFamilies r)/fromIntegral allVotes) chosen
       , selUnanimous=length executable<=1 && not (null executable) && length executable==length groups
       , selWeights=w, selQueries=length queries }

-- Make the chosen candidate the selected hypothesis of a search result.  The retained
-- candidates, their costs and the search certificate (which is about the cost order, not
-- about this choice) are left as they are; the reason records the re-ranking.
applySelection :: Selection -> F1Result -> F1Result
applySelection sel r=case selChosen sel of
  Nothing->r
  Just rk | Just (cdScene c)==f1ResultScene r -> r
          | otherwise -> case fsLayers (cdScene c) of
              [l]->r {frProgram=Just (programOfLayer (fsCanvas (cdScene c)) (fsBase (cdScene c)) l),frScene=Nothing,frCost=Just (cdCost c),frShapeCost=Just (cdCost c-f1SceneCost (cdScene c)),frReason=why}
              _->r {frProgram=Nothing,frScene=Just (cdScene c),frCost=Just (cdCost c),frShapeCost=Just (cdCost c-f1SceneCost (cdScene c)),frReason=why}
    where c=rkCandidate rk
          why="selected among "++show (length (selRanking sel))++" train-exact candidates by generalisation evidence (penalised cost "++show (rkPenalised rk)++", C(H) "++show (cdCost c)
              ++maybe "" (\n->", leave-one-out support "++show n) (rkLooSupport rk)++"): "++f1SceneText (cdScene c)

-- The gate's use of the selection: training evidence only (no query input is available to
-- the synthesiser), the leave-one-out report when the configuration asks for it.
selectResult :: F1Config -> [(Grid,Grid)] -> F1Result -> (F1Result,Maybe Selection)
selectResult cfg pairs r
  | not (fcSelect cfg) || frStatus r/=F1TrainExact = (r,Nothing)
  | otherwise =
      let loo=if fcSelectLoo cfg then Just (leaveOneOut searchF1 (cfg {fcSelect=False,fcSelectLoo=False}) pairs) else Nothing
          sel=selectF1 defaultSelectWeights pairs [] loo (candidatesOf r)
      in (applySelection sel r,Just sel)

-- ---------------------------------------------------------------- leave-one-out

data LooReport = LooReport
  { looFolds :: Int
  , looFitted :: Int                         -- folds whose search found a train-exact hypothesis on the other pairs
  , looHeldExact :: Int                      -- folds whose SELECTED hypothesis predicts the held-out pair exactly
  , looDetails :: [(Int,Bool,Bool,String)]   -- (held-out index, fitted, held-out exact, selected text)
  , looSupport :: M.Map F1Scene Int          -- per hypothesis: folds in which it is among the retained fits
  } deriving (Eq,Show)

-- For every training pair: search on the remaining pairs (each fold with 1/n of the work
-- budget, so the whole report costs about one search) and test the fold's selected
-- hypothesis on the held-out pair.  A candidate's support is the number of folds in which
-- it is itself among the fold's retained fits: it would also have been found from less data.
-- With fewer than two pairs there is nothing to leave out.
leaveOneOut :: (F1Config -> [(Grid,Grid)] -> F1Result) -> F1Config -> [(Grid,Grid)] -> LooReport
leaveOneOut search cfg pairs
  | n<2 = LooReport 0 0 0 [] M.empty
  | otherwise =
      let foldCfg=cfg {fcWorkBudget=max 1 (fcWorkBudget cfg `div` n)}
          folds=[ (i,r,held) | i<-[0..n-1], let rest=[p | (j,p)<-zip [0::Int ..] pairs, j/=i], let r=search foldCfg rest
                , let (x,y)=pairs !! i, let held=maybe False (\sc->runF1SceneProgram sc x==Right y) (f1ResultScene r) ]
          fitted r=frStatus r==F1TrainExact
      in LooReport
           { looFolds=n, looFitted=length [() | (_,r,_)<-folds, fitted r], looHeldExact=length [() | (_,r,h)<-folds, fitted r, h]
           , looDetails=[(i,fitted r,fitted r && h,maybe "" f1SceneText (f1ResultScene r)) | (i,r,h)<-folds]
           , looSupport=M.fromListWith (+) [(cdScene c,1) | (_,r,_)<-folds, fitted r, c<-nub (candidatesOf r)] }
  where n=length pairs

-- ---------------------------------------------------------------- JSON

featuresJSON :: CandidateFeatures -> String
featuresJSON f=jobj
  [("cost",show (cfCost f)),("layers",show (cfLayers f)),("literal_ints",show (cfLiteralInts f)),("coincident_literals",show (cfCoincidentLiterals f)),("literal_colours",show (cfLiteralColours f))
  ,("derived_varying",show (cfDerivedVarying f)),("derived_constant_on_training",show (cfDerivedConstant f))
  ,("operators",show (cfOperators f)),("unsupported_operators",show (cfUnsupportedOps f)),("uneven_operators",show (cfUnevenOps f))
  ,("vacuous_layers",show (cfVacuousLayers f)),("size_conditions",show (cfSizeConditions f)),("training_errors",show (cfTrainErrors f)),("applicability_conditions",jarr (map jstr (cfConditions f)))]

rankedJSON :: Ranked -> String
rankedJSON r=jobj
  [("candidate_index",show (cdIndex (rkCandidate r))),("text",jstr (f1SceneText (cdScene (rkCandidate r)))),("cost_total",show (cdCost (rkCandidate r)))
  ,("penalised_cost",show (rkPenalised r)),("query_errors",show (rkQueryErrors r)),("prediction_group",show (rkGroup r))
  ,("group_family_votes",show (rkGroupFamilies r)),("leave_one_out_support",jmaybe show (rkLooSupport r)),("features",featuresJSON (rkFeatures r))]

selectionJSON :: Selection -> String
selectionJSON s=jobj
  [("policy",jstr "lexicographic: query execution errors, leave-one-out support, family votes of the prediction group, penalised cost, cost, search order; weights are declared priors, not fitted")
  ,("weights",let w=selWeights s in jobj [("unsupported_operator",show (swUnsupported w)),("uneven_operator",show (swUneven w)),("literal",show (swLiteral w)),("constant_derived",show (swConstantDerived w)),("vacuous_layer",show (swVacuousLayer w)),("coincident_literal",show (swCoincident w)),("size_condition",show (swSizeCondition w))])
  ,("query_inputs",show (selQueries s)),("query_outputs_used",jbool False)
  ,("chosen",jmaybe rankedJSON (selChosen s))
  ,("agreement",jmaybe show (selAgreement s)),("unanimous",jbool (selUnanimous s))
  ,("prediction_groups",jarr [jobj [("members",jarr (map show (pgMembers g))),("family_votes",show (pgFamilies g)),("query_errors",show (pgErrors g))] | g<-selGroups s])
  ,("ranking",jarr (map rankedJSON (selRanking s)))]

looJSON :: LooReport -> String
looJSON r=jobj
  [("folds",show (looFolds r)),("fitted",show (looFitted r)),("held_out_exact",show (looHeldExact r))
  ,("details",jarr [jobj [("held_out_pair",show i),("fitted",jbool f),("held_out_exact",jbool h),("selected",jstr t)] | (i,f,h,t)<-looDetails r])]
