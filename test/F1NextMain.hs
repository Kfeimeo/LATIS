-- Unit and mechanism tests for the opt-in F1 extensions:
--   geometry operators (Transform D4 / Translate / Concat / Intersect), observation
--   classes, residual-driven two-layer scenes, generalisation-aware candidate selection.
-- These are mechanism checks on small hand-written tasks, not an evaluation.
--
--   F1NextMain                  run the checks
--   F1NextMain --export FILE    also write replay cases (scene JSON, input, Haskell output or
--                               error) for the independent Python interpreter
--                               (scripts/check_f1_next.py)
module Main (main) where

import Latent.Grid
import Synthesis.Collection.Geometry.View (ViewId(..))
import Synthesis.Collection.Construct.D4
import Synthesis.Collection.Construct.F1Lang
import Synthesis.Collection.Construct.F1Constraint
import Synthesis.Collection.Construct.F1Search
import Synthesis.Collection.Construct.F1Select
import Synthesis.Collection.Construct.ShapeAlg (Dir(..))
import Synthesis.Collection.Construct.Types
import qualified Synthesis.Collection.Construct.Program as CP
import qualified Data.IntSet as IS
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Data.List (isInfixOf, nub)
import Data.Maybe (isJust, isNothing)
import Control.Monad (unless)
import System.Environment (getArgs)
import System.Exit (exitFailure)
import Synthesis.Collection.Diagnostics (jstr, jobj, jarr)

g :: [[Int]] -> Grid
g=either error id . mkGrid

check :: String -> Bool -> IO Bool
check name ok=putStrLn ((if ok then "PASS " else "FAIL ")++name)>>pure ok

flipX, flipY, rot180, tile :: Grid -> Grid
flipX=g . map reverse . rows
flipY=g . reverse . rows
rot180=flipX . flipY
tile a=g (zipWith (++) (rows a) (rows (flipX a))++zipWith (++) (rows (flipY a)) (rows (rot180 a)))

pts :: [(Int,Int)] -> S.Set Coord
pts=S.fromList . map (uncurry Coord)

main :: IO ()
main=do
  let view=F1View LegacyView Mono4
      view8=F1View LegacyView Mono8
      objs=SObjects view
      -- ---------------------------------------------------------------- D4
      probe=(3,2,pts [(0,0),(1,0),(1,1)])
      pack (w,h,cells)=(w,h,IS.fromList [y*64+x | Coord x y<-S.toList cells])
      -- ---------------------------------------------------------------- interpreter
      small=g [[1,1,0],[0,1,0]]
      env=f1Env Nothing small
      a=HSet objs
      ev=either (Left . errorText) Right . evalShapeF1 env Nothing
      shifted=HTranslate (ILit 1) (ILit 0) a
      normalCases=
        [ HTransform DFlipX (HTransform DFlipX a), HTransform DRot90 (HTransform DRot90 a)
        , HUnion (HTransform DFlipX a) (HTransform DFlipX shifted), HDiff (HTransform DRot180 a) (HTransform DRot180 shifted)
        , HTransform DRot90 (HRect (ILit 2) (ILit 3)), HTransform DFlipY (HDiag (ILit 3) DownRight), HTransform DTranspose (HDiag (ILit 3) DownRight)
        , HConcat AX (HConcat AX a a) a, HIntersect shifted a, HIntersect a a, HTransform DTranspose (HFrame a)
        , HTransform DRot270 (HTransform DRot90 (HConcat AY a (HTransform DFlipY a))), HMul (HTransform DRot90 a) (HTransform DRot90 a) ]
      -- ---------------------------------------------------------------- constraints
      tcBase=TaskConstraint [[ShapeConstraint (IS.fromList [0,1]) (IS.fromList [64,65]) (FrameExact 2 2)]] [[PosFixed 0 0]] [[]] Nothing (Just [[(2,2)]]) True False False FLayerFrame [M.empty] [Dimensions 2 2] [[1]]
      tcWide=TaskConstraint [[ShapeConstraint (IS.fromList [0,1,64,65]) (IS.fromList [2,3,66,67]) (FrameExact 4 2)]] [[PosFixed 0 0]] [[]] Nothing (Just [[(4,2)]]) True False False FLayerFrame [M.empty] [Dimensions 4 2] [[1]]
      flippedGoal=propagateTransform DFlipY tcBase
      -- ---------------------------------------------------------------- geometry search
      a1=g [[1,0,0],[1,2,0],[0,2,2]]; a2=g [[3,3,0,0],[0,0,0,4],[0,0,4,4]]; a3=g [[0,6,0],[0,6,7],[0,0,7],[0,0,0]]
      flipPairs=[(a1,flipX a1),(a2,flipX a2)]
      flipGeo=searchF1 f1GeometryCfg flipPairs
      b1=g [[1,1,0],[1,0,0],[0,0,0]]; b2=g [[0,3,0],[3,3,0],[0,0,3]]; b3=g [[4,0,0],[0,4,4],[0,0,4]]
      tileGeo=searchF1 f1GeometryCfg [(b1,tile b1),(b2,tile b2)]
      heldExact r x y=fmap (\sc->runF1SceneProgram sc x==Right y) (f1ResultScene r)==Just True
      -- ---------------------------------------------------------------- observation classes
      labelled=[("a",1),("b",1),("c",2),("d",3),("e",2)] :: [(String,Int)]
      flipClass=searchF1 f1GeometryCfg {fcClasses=True} flipPairs
      prefixOf name r=head ([(c,m) | (nm,c,m)<-frClassPrefix r, nm==name]++[(-1,-1)])
      fixedScopes=maybe [] (\p->[fpScope p]) (frProgram flipGeo)
      fixedAtoms=[HInCanvas OVar,HObj OVar,HSet objs,HSet (SObjects view8),HRowBand OVar,HColBand OVar]
      fixedPlain=searchF1WithUniverse f1GeometryCfg fixedScopes fixedAtoms flipPairs
      fixedClass=searchF1WithUniverse f1GeometryCfg {fcClasses=True} fixedScopes fixedAtoms flipPairs
      -- ---------------------------------------------------------------- layers
      l1=g [[5,5,5,0,0,0],[5,5,5,0,5,0],[0,0,0,0,0,0],[0,0,5,5,0,0]]
      l1o=g [[1,1,1,0,0,0],[1,1,1,0,2,0],[0,0,0,0,0,0],[0,0,5,5,0,0]]
      l2=g [[0,0,0,0,0],[5,0,5,5,0],[0,0,5,5,0],[0,0,0,0,0],[5,5,5,0,0]]
      l2o=g [[0,0,0,0,0],[2,0,1,1,0],[0,0,1,1,0],[0,0,0,0,0],[5,5,5,0,0]]
      l3=g [[5,5,0,0],[0,0,0,5],[5,5,5,0],[5,5,5,0],[5,5,5,0]]
      l3o=g [[5,5,0,0],[0,0,0,2],[1,1,1,0],[1,1,1,0],[1,1,1,0]]
      layerPairs=[(l1,l1o),(l2,l2o)]
      largest=OUnique 1 objs; smallest=OUnique 2 objs
      layerA=F1Layer (With largest) (HInCanvas OVar) (CLitF 1) (COrigin,COrigin)
      layerB=F1Layer (With smallest) (HInCanvas OVar) (CLitF 2) (COrigin,COrigin)
      sceneAB=F1Scene FAsInput BKeepInput [layerA,layerB]
      progA=programOfLayer FAsInput BKeepInput layerA
      progB=programOfLayer FAsInput BKeepInput layerB
      clash=F1Scene FAsInput BKeepInput [layerA,layerA {flColour=CLitF 3}]
      agree=F1Scene FAsInput BKeepInput [layerA,layerA]
      layered=searchF1 f1LayeredCfg layerPairs
      singleOnly=searchF1 f1ReferentCfg layerPairs
      partial=searchF1Layer LayerPartial f1ReferentCfg layerPairs
      recolour x=g [[if c==5 then 3 else c | c<-row] | row<-rows x]
      plainPairs=[(l1,recolour l1),(l2,recolour l2)]
      plainSingle=searchF1 f1ReferentCfg plainPairs
      plainLayered=searchF1 f1LayeredCfg plainPairs
      -- ---------------------------------------------------------------- selection
      -- the largest object is a solid 3x3 block in both training inputs; its repainting is explained
      -- by a constant 3x3 rectangle and by a rectangle of the object's own extent
      s1=g [[5,5,5,0,0],[5,5,5,0,5],[5,5,5,0,0],[0,0,0,0,0]]
      s1o=g [[1,1,1,0,0],[1,1,1,0,5],[1,1,1,0,0],[0,0,0,0,0]]
      s2=g [[0,0,0,0,0,0],[5,0,5,5,5,0],[0,0,5,5,5,0],[0,0,5,5,5,0]]
      s2o=g [[0,0,0,0,0,0],[5,0,1,1,1,0],[0,0,1,1,1,0],[0,0,1,1,1,0]]
      sq=g [[5,5,5,5,0,5],[5,5,5,5,0,0],[0,0,0,0,0,0]]
      sqo=g [[1,1,1,1,0,5],[1,1,1,1,0,0],[0,0,0,0,0,0]]
      selPairs=[(s1,s1o),(s2,s2o)]
      rectScene scopeSet w h=F1Scene FAsInput BKeepInput [F1Layer (With (OUnique 1 scopeSet)) (HRect w h) (CLitF 1) (CKeep OVar,CKeep OVar)]
      constScene=rectScene objs (ILit 3) (ILit 3)
      constScene8=rectScene (SObjects view8) (ILit 3) (ILit 3)
      attrScene=rectScene objs (IWidth OVar) (IHeight OVar)
      idleScene=F1Scene FAsInput BKeepInput [F1Layer (With largest) (HDiff (HObj OVar) (HDiff (HObj OVar) (HObj OVar))) (CLitF 1) (CKeep OVar,CKeep OVar)]
      cand i sc=Candidate sc (f1SceneCost sc) i
      cands=[cand 0 constScene,cand 1 constScene8,cand 2 attrScene]
      trainExact sc=all (\(x,y)->runF1SceneProgram sc x==Right y) selPairs
      feat=candidateFeatures (map fst selPairs)
      selQ=selectF1 defaultSelectWeights selPairs [sq] Nothing cands
      selNoQ=selectF1 defaultSelectWeights selPairs [] Nothing cands
      chosenScene=fmap (cdScene . rkCandidate) . selChosen
      groupWith i sel=head ([grp | grp<-selGroups sel, i `elem` pgMembers grp]++[PredictionGroup [] [] 0 0])
      loo=leaveOneOut searchF1 f1ReferentCfg [(l1,recolour l1),(l2,recolour l2),(l3,recolour l3)]
      slack=searchF1 f1GeometryCfg {fcCostSlack=2} flipPairs
      (gated,gatedSel)=selectResult f1GeometryCfg {fcCostSlack=2,fcSelect=True} flipPairs slack
  tests<-sequence
    [ -- D4
      check "D4: composition is the composition of the actions" (and [d4ApplySet (d4Compose x y) probe==d4ApplySet x (d4ApplySet y probe) | x<-allD4, y<-allD4])
    , check "D4: eight distinct elements, inverses, associativity" (length (nub [d4ApplySet d probe | d<-allD4])==8 && all (\d->d4Compose d (d4Inverse d)==DId && d4Compose (d4Inverse d) d==DId) allD4
        && and [d4Compose (d4Compose x y) z==d4Compose x (d4Compose y z) | x<-allD4, y<-allD4, z<-allD4])
    , check "D4: packed action and inverse image agree with the set action" (and [d4ApplyPacked d (pack probe)==pack (d4ApplySet d probe) | d<-allD4]
        && and [let (w,h,cells)=d4ApplyPacked d (pack probe) in d4InversePacked d (w,h) cells==(\(_,_,c)->c) (pack probe) | d<-allD4])
      -- interpreter
    , check "Transform: quarter turn swaps the frame, mirror keeps it" (ev (HTransform DRot90 a)==Right (2,3,pts [(1,0),(1,1),(0,1)]) && ev (HTransform DFlipX a)==Right (3,2,pts [(2,0),(1,0),(1,1)]))
    , check "Concat: frames side by side; unequal cross extents reject" (ev (HConcat AX a (HTransform DFlipX a))==Right (6,2,pts [(0,0),(1,0),(1,1),(5,0),(4,0),(4,1)])
        && either (isInfixOf "FrameMismatch") (const False) (ev (HConcat AY a (HTransform DRot90 a))))
    , check "Intersect and Translate: same frame; leaving the frame rejects" (ev (HIntersect a (HTransform DFlipX a))==Right (3,2,pts [(1,0),(1,1)])
        && ev shifted==Right (3,2,pts [(1,0),(2,0),(2,1)]) && either (isInfixOf "TranslateOutsideFrame") (const False) (ev (HTranslate (ILit 2) (ILit 0) a))
        && ev (HTranslate (INeg (ILit 1)) (ILit 0) shifted)==ev a)
    , check "frame kinds: mirror keeps the kind, quarter turn and Concat are free" (shapeKind (HTransform DFlipX a)==shapeKind a && shapeKind (HTransform DRot90 a)==KFree && shapeKind (HConcat AX a a)==KFree && shapeKind (HIntersect a a)==shapeKind a)
    , check "normal forms: normalisation preserves the denotation and never costs more" (all (\e->ev (normalizeShape e)==ev e && shapeNormalTop (normalizeShape e) && shapeSharedCost (normalizeShape e)<=shapeSharedCost e) normalCases)
    , check "normal forms: the group identities are applied" (normalizeShape (HTransform DFlipX (HTransform DFlipX a))==a && normalizeShape (HTransform DRot90 (HTransform DRot90 a))==HTransform DRot180 a
        && normalizeShape (HUnion (HTransform DFlipX a) (HTransform DFlipX shifted))==HTransform DFlipX (HUnion a shifted) && normalizeShape (HTransform DRot90 (HRect (ILit 2) (ILit 3)))==HRect (ILit 3) (ILit 2)
        && not (shapeNormalTop (HTransform DId a)) && not (shapeNormalTop (HTransform DFlipX (HTransform DFlipY a))))
    , check "shared cost: a mirrored copy pays for the transform and one reference" (shapeSharedCost (HConcat AX a (HTransform DFlipX a))==shapeSharedCost a+3)
      -- inverse propagation
    , check "Transform goal: the operand gets the inverse image; no Transform below a Transform" (fmap tcPerCase flippedGoal==Just [[ShapeConstraint (IS.fromList [64,65]) (IS.fromList [0,1]) (FrameExact 2 2)]]
        && maybe False (isNothing . propagateTransform DFlipX) flippedGoal
        && taskSatisfies tcBase KFree [[Right (d4ApplyPacked DFlipY (2,2,IS.fromList [64,65]))]])
    , check "Transform goal: a quarter turn cannot meet a canvas-kind requirement" (isNothing (propagateTransform DRot90 tcBase {tcRequiredKind=Just KCanvas}) && isJust (propagateTransform DFlipX tcBase {tcRequiredKind=Just KCanvas}))
    , check "Concat goal: the left operand fixes the split and the right remainder" (fmap tcPerCase (propagateConcatRight AX tcWide [[Right (2,2,IS.fromList [0,1,64,65])]])==Just [[ShapeConstraint IS.empty (IS.fromList [0,1,64,65]) (FrameExact 2 2)]]
        && isNothing (propagateConcatRight AX tcWide [[Right (2,2,IS.fromList [0])]]) && isNothing (propagateConcatRight AX tcWide [[Right (2,3,IS.fromList [0,1,64,65])]]))
    , check "Translate goal: required cells are shifted back" (fmap (map (map scRequired) . tcPerCase) (propagateShift tcBase [[Right (1,0)]])==Nothing
        && fmap (map (map scRequired) . tcPerCase) (propagateShift tcBase {tcPerCase=[[ShapeConstraint (IS.fromList [1]) (IS.fromList [0]) (FrameExact 2 2)]]} [[Right (1,0)]])==Just [[IS.fromList [0]]])
      -- geometry search
    , check "search: whole-grid mirror is found with geometry and transfers" (frStatus flipGeo==F1TrainExact && frOptimal flipGeo && maybe False (shapeUsesGeometry . fpShape) (frProgram flipGeo) && heldExact flipGeo a3 (flipX a3))
    , check "search: 2x2 tile of mirrored copies is found and transfers" (frStatus tileGeo==F1TrainExact && maybe False (any (shapeUsesGeometry . flShape) . fsLayers) (f1ResultScene tileGeo) && heldExact tileGeo b3 (tile b3))
      -- observation classes
    , check "classes: class-first slots" (map fst (classPrefixBy 2 1 snd labelled)==["a","c"] && map fst (classPrefixBy 2 2 snd labelled)==["a","b","c","e"]
        && map fst (classRoundRobin 4 snd labelled)==["a","c","d","b"] && map fst (classRoundRobin 2 snd labelled)==["a","c"])
    , check "classes: a fixed universe gives the same fits, costs and certificate" (frFits fixedClass==frFits fixedPlain && frCost fixedClass==frCost fixedPlain && frOptimal fixedClass==frOptimal fixedPlain && frStatus fixedPlain==F1TrainExact)
    , check "classes: combinations are evaluated once per class pair" (frClassHits fixedClass>0 && frClassEvals fixedClass>0 && frWork fixedClass<=frWork fixedPlain)
    , check "classes: the prefixes keep the frozen number of slots and cover at least as many classes" (
        let (c,m)=prefixOf "set_mask" flipClass; (cf,_)=prefixOf "set_mask_frozen_prefix" flipClass
            (pc,pm)=prefixOf "part_mask" flipClass; (pcf,_)=prefixOf "part_mask_frozen_prefix" flipClass
            (avail,_)=prefixOf "sets_available" flipClass
        in m<=12 && pm<=4 && c>=cf && pc>=pcf && c==min 12 avail && pc==min 4 avail)
    , check "classes: the mirror task keeps its optimum" (frStatus flipClass==F1TrainExact && frCost flipClass==frCost flipGeo && heldExact flipClass a3 (flipX a3))
      -- layers
    , check "scene: two layers render; one layer is exactly its program" (runF1SceneProgram sceneAB l1==Right l1o && runF1SceneProgram sceneAB l3==Right l3o
        && runF1SceneProgram (sceneOfProgram progA) l1==runF1Program progA l1 && f1SceneCost (sceneOfProgram progA)==f1Cost progA && f1SceneText (sceneOfProgram progA)==f1Text progA)
    , check "scene: layers are unordered; a conflicting overlap is an error, an agreeing one is not" (runF1SceneProgram sceneAB {fsLayers=[layerB,layerA]} l1==Right l1o
        && either (isInfixOf "two layers paint") (const False) (runF1SceneProgram clash l1) && runF1SceneProgram agree l1==runF1Program progA l1)
    , check "scene: sub-terms are shared across layers" (f1SceneCost sceneAB<f1Cost progA+f1Cost progB-2 && f1SceneCost sceneAB<=f1SceneTreeCost sceneAB)
    , check "layers: one layer cannot explain two new colours" (frStatus singleOnly/=F1TrainExact)
    , check "layers: the residual search finds a two-layer scene that transfers" (frStatus layered==F1TrainExact && isNothing (frProgram layered) && fmap (length . fsLayers) (frScene layered)==Just 2
        && heldExact layered l3 l3o && frSearchStatus layered=="LayeredResidualHeuristic" && not (frOptimal layered))
    , check "layers: every retained scene is train-exact and costed by the shared scene tree" (not (null (frSceneFits layered)) && all (\(sc,t)->all (\(x,y)->runF1SceneProgram sc x==Right y) layerPairs && t>=f1SceneCost sc) (frSceneFits layered)
        && fmap snd (lookup 0 (zip [0::Int ..] (frSceneFits layered)))==frCost layered)
    , check "layers: a first layer explains the cells of its own colour only" (not (null (frFits partial)) && all (\(_,p,_)->all (\(x,y)->either (const False) (\ex->all (\(q,c)->cell y q==Just c) (M.toList (f1Painted ex))) (runF1 p x)) layerPairs) (frFits partial)
        && all (\(_,p,_)->any (\(x,y)->runF1Program p x/=Right y) layerPairs) (frFits partial))
    , check "layers: a task one layer explains is untouched" (frStatus plainSingle==F1TrainExact && frProgram plainLayered==frProgram plainSingle && frCost plainLayered==frCost plainSingle && isNothing (frScene plainLayered) && frOptimal plainLayered==frOptimal plainSingle)
    , check "layers: the construct program executes the scene" (CP.runConstructProgram (CP.mkConstructProgram "test" (CP.SceneF1Layers sceneAB)) l3==Right l3o
        && CP.programKind (CP.mkConstructProgram "test" (CP.SceneF1Layers sceneAB))=="constructive_f1_layers")
      -- selection
    , check "selection: the hand-written candidates are train-exact" (all trainExact [constScene,constScene8,attrScene,idleScene])
    , check "selection: families ignore the view hypothesis and normal-form variants, not literals" (familyOf constScene==familyOf constScene8 && familyOf constScene/=familyOf attrScene
        && familyOf (rectScene objs (ILit 3) (ILit 3))/=familyOf (rectScene objs (ILit 3) (ILit 2))
        && familyOf sceneAB {fsLayers=[layerA {flShape=HTransform DFlipX (HTransform DFlipX (HInCanvas OVar))},layerB]}==familyOf sceneAB {fsLayers=[layerB,layerA]})
    , check "selection: literals that coincide with an object attribute are counted" (cfLiteralInts (feat (cand 0 constScene))==2 && cfCoincidentLiterals (feat (cand 0 constScene))==2
        && cfLiteralInts (feat (cand 2 attrScene))==0 && cfDerivedConstant (feat (cand 2 attrScene))==2 && cfCoincidentLiterals (feat (cand 2 attrScene))==0)
    , check "selection: an operator that changes nothing on the training data is unsupported" (cfUnsupportedOps (feat (cand 3 idleScene))==1 && cfUnsupportedOps (feat (cand 2 attrScene))==0
        && penalisedCost defaultSelectWeights (feat (cand 3 idleScene))>cfCost (feat (cand 3 idleScene)))
    , check "selection: size conditions are read off the syntax" (cfSizeConditions (feat (cand 4 (F1Scene FLayerFrame (BBlank (CLitF 0)) [F1Layer Once (HPart objs (Part AX 2 0)) (CLitF 1) (COrigin,COrigin)])))==1
        && cfSizeConditions (feat (cand 2 attrScene))==0 && any (isInfixOf "selects exactly one object") (cfConditions (feat (cand 2 attrScene))))
    , check "selection: predictions are grouped; view variants vote once" (length (selGroups selQ)==2 && pgMembers (groupWith 0 selQ)==[0,1] && pgFamilies (groupWith 0 selQ)==1 && pgFamilies (groupWith 2 selQ)==1 && not (selUnanimous selQ))
    , check "selection: the attribute reading wins and predicts the new size" (chosenScene selQ==Just attrScene && chosenScene selNoQ==Just attrScene && runF1SceneProgram attrScene sq==Right sqo && runF1SceneProgram constScene sq/=Right sqo)
    , check "selection: the lowest cost alone would keep the constant" (f1SceneCost constScene<f1SceneCost attrScene)
    , check "leave-one-out: every fold refits and predicts its held-out pair" (looFolds loo==3 && looFitted loo==3 && looHeldExact loo==3)
    , check "cost slack: the optimum and its certificate are unchanged, the window keeps the earlier fits" (frCost slack==frCost flipGeo && frOptimal slack && all (`elem` frFits slack) (frFits flipGeo) && length (frFits slack)>=length (frFits flipGeo))
    , check "gate selection: the selected candidate is train-exact and comes from the retained fits" (isJust gatedSel && frStatus gated==F1TrainExact
        && maybe False (\sc->all (\(x,y)->runF1SceneProgram sc x==Right y) flipPairs && sc `elem` map cdScene (candidatesOf slack)) (f1ResultScene gated))
    ]
  putStrLn (show (length (filter id tests))++"/"++show (length tests)++" passed")
  -- replay cases: every geometry operator, an error of each new kind, the searched programs
  let gridJ x=jarr [jarr (map show row) | row<-rows x]
      caseJ (name,sc,x)=jobj [("name",jstr name),("scene",f1SceneJSON sc),("input",gridJ x)
                             ,("expected",either (const "null") gridJ (runF1SceneProgram sc x)),("expected_error",either jstr (const "null") (runF1SceneProgram sc x))]
      oneShape sh=F1Scene FLayerFrame (BBlank (CLitF 0)) [F1Layer Once sh (CLitF 1) (COrigin,COrigin)]
      shapeCases=[("transform-"++d4Text d,oneShape (HTransform d a),small) | d<-nonIdentityD4]
        ++[("concat-x",oneShape (HConcat AX a (HTransform DFlipX a)),small),("concat-y",oneShape (HConcat AY a (HTransform DFlipY a)),small)
          ,("concat-mismatch",oneShape (HConcat AY a (HTransform DRot90 a)),small),("intersect",oneShape (HIntersect a (HTransform DFlipX a)),small)
          ,("translate",oneShape shifted,small),("translate-neg",oneShape (HTranslate (INeg (ILit 1)) (ILit 0) shifted),small)
          ,("translate-outside",oneShape (HTranslate (ILit 2) (ILit 0) a),small),("layers",sceneAB,l3),("layers-swapped",sceneAB {fsLayers=[layerB,layerA]},l1)
          ,("layers-conflict",clash,l1),("layers-agree",agree,l1),("attribute-rect",attrScene,sq)]
      searched=[("searched-mirror-"++show i,sc,x) | Just sc<-[f1ResultScene flipGeo], (i,x)<-zip [0::Int ..] [a1,a2,a3]]
        ++[("searched-tile-"++show i,sc,x) | Just sc<-[f1ResultScene tileGeo], (i,x)<-zip [0::Int ..] [b1,b2,b3]]
        ++[("searched-layers-"++show i,sc,x) | Just sc<-[f1ResultScene layered], (i,x)<-zip [0::Int ..] [l1,l2,l3]]
  args<-getArgs
  case args of
    ["--export",path]->writeFile path (jobj [("language",jstr f1LangVersion),("cases",jarr (map caseJ (shapeCases++searched)))])
    _->pure ()
  unless (and tests) exitFailure
