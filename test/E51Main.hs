module Main where
import Synthesis.Collection.Output.Template
import Synthesis.Collection.Output.Induce
import Synthesis.Collection.Output.StructuralHoles
import Synthesis.Collection.Output.Binding
import Synthesis.Collection.Output.MapConstruct
import Synthesis.Collection.Geometry.View
import Synthesis.Collection.Diagnostics (jobj,jarr,jstr,jbool)
import ARC.BindingMechanism
import Latent.Grid
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Data.List (nub,sort,isInfixOf)
import Data.Maybe (isJust,fromJust)
import Control.Monad (forM,forM_,unless)
import System.Directory (createDirectoryIfMissing)
import System.Environment (lookupEnv)

grid w h cells=either error id (mkGrid [[M.findWithDefault 0 (x,y) (M.fromList [((a,b),c) | (a,b,c)<-cells]) | x<-[0..w-1]] | y<-[0..h-1]])
rect x y w h c=[(x+a,y+b,c) | a<-[0..w-1],b<-[0..h-1]]
skFor sc values=Skeleton sc bs hs [] [] (costBreakdown (length bs) 0 1 [] sc) 1 [(k,True) | (k,_)<-bs] [] (Right ()) [] Nothing
  where
    bs=[(k,M.fromList xs) | (k,xs)<-zip [0..] values]
    os=occurrences sc
    hs=[let o=head [o | o<-os,ocHole o==h] in HoleInfo h (ocType o) (ocPath o) [(k,b M.! h) | (k,b)<-bs] [] (length [o | o<-os,ocHole o==h]) "OutputObserved" "NotAttempted" | h<-nub (map ocHole os)]
irFor sk=(induceOutputSkeleton induceOff []) {irBest=Just sk,irStatus=StructureVerifiedAllOutputs}
cfg=bindOn {bcMapEnabled=True,bcJointReferents=True,bcStructuralPrior=True,bcStructuralHoles=True,bcMapSafePrune=True}
fixture fam s=head [i | i<-instancesB,ibFamily i==fam,ibSeed i==s]
solve c i=bindTask c (ibTrain i) (induceOutputSkeleton induceOn (map snd (ibTrain i)))
exactHeld i r=maybe False (\p->runBoundOutputProgram p (fst (ibHeld i))==Right (snd (ibHeld i))) (brProgram r)

main=do
  output<-lookupEnv "LATIS_E51_OUT"
  let out=maybe "results/stage_e51/e51-20261030-main" id output++"/validation"
  createDirectoryIfMissing True out
  rows<-fmap concat $ forM [1..3] $ \s->do
    let check name ok=do putStrLn ((if ok then "PASS " else "FAIL ")++name++" seed="++show s);pure (name,s,ok)
        n=3+s
        accidental=TCanvas (ILit 20) (ILit 20) (BgLit 0)
          [TSingle (TPlace (TRect (ILit 0) (ILit 0) (ILit 1) (ILit 1)) (CLit 2) (ILit 1) (IHole 0))
          ,TSingle (TPlace (TRect (ILit 0) (ILit 0) (ILit 1) (IOff 0 1)) (CLit 3) (ILit 8) (ILit 1))]
        a=skFor accidental [[(0,n)],[(0,n+1)],[(0,n+2)]]
        a'=splitSkeleton a
    r1<-check "ObservedEqualAcrossDifferentFrames" (length (skHoles a')==2 && all snd (skRenderOk a') && "ObservedOnly" `isInfixOf` couplingJSON a)
    let shell=TDiff (TRect (ILit 0) (ILit 0) (IHole 0) (IHole 1)) (TRect (ILit 1) (ILit 1) (IOff 0 (-1)) (IOff 1 (-1)))
        shsk=skFor (TCanvas (ILit 20) (ILit 20) (BgLit 0) [TSingle (TPlace shell (CLit (1+s)) (ILit 1) (ILit 1))]) [[(0,n),(1,n+1)],[(0,n+1),(1,n+2)]]
    r2<-check "TrueSharedHoleFromShell" (length (skHoles (splitSkeleton shsk))==2 && all snd (skRenderOk (splitSkeleton shsk)))
    let square=skFor (TCanvas (IHole 0) (IHole 0) (BgLit s) []) [[(0,n)],[(0,n+2)]]
    r3<-check "SquareCanvasLegitimateCoupling" (length (skHoles (splitSkeleton square))==1 && all snd (skRenderOk (splitSkeleton square)))
    let illegalScene=TCanvas (ILit 10) (ILit 10) (BgLit 0) [TSingle (TPlace (TRect (ILit 0) (ILit 0) (IHole 0) (ILit 0)) (CLit s) (ILit 1) (ILit 1))]
        illegal=BoundOutputProgram (SkeletonBody illegalScene (M.singleton 0 (XObj LegacyView LargestObject AttrY)) M.empty) "negative" "E51/strict"
    r4<-check "AccidentalAbsoluteVsLocal" (not (strictFrame FLenX (XObj LegacyView LargestObject AttrX)) && not (strictFrame FX (XMod2 XCanvasW)) && not (strictFrame FCount (XMod2 (XSub XCanvasW (XObj LegacyView LargestObject AttrX)))) && not (strictFrame FX (XSub XCanvasW (XObj LegacyView LargestObject AttrX))) && frameOfIntX (XSub (XObj LegacyView LargestObject AttrX) (XObj LegacyView SmallestObject AttrX))==Just FLenX && either (const True) (const False) (runBoundOutputProgram illegal (grid 10 10 (rect 1 2 2 2 s))))
    -- Two input referents agree on train. The unrelated large object moves on heldout.
    let c=1+s
        inp i held=let w=3+i in grid 20 14 (rect (if held then 10 else w-3) 1 5 4 8++rect 9 9 w 1 c)
        target i=grid 12 6 (rect 1 1 (3+i) 1 c)
        sc=TCanvas (ILit 12) (ILit 6) (BgLit 0) [TSingle (TPlace (TRect (ILit 0) (ILit 0) (IHole 0) (ILit 0)) (CLit c) (ILit 1) (ILit 1))]
        sk=skFor sc [[(0,2+i)] | i<-[0..2]]
        pairs=[(inp i False,target i) | i<-[0..2]]
        freeze c'=bindTask c' pairs (irFor sk)
        ranked=freeze cfg {bcStructuralHoles=False,bcMapEnabled=False}
        noPrior=freeze cfg {bcStructuralHoles=False,bcStructuralPrior=False,bcMapEnabled=False}
        frozen=map (fmap boundProgramJSON . brProgram) [ranked,noPrior]
    -- Write frozen programs BEFORE calling the heldout input or opening its target.
    writeFile (out++"/referent-freeze-"++show s++".json") (jobj [("seed",show s),("programs",jarr [maybe "null" id p | p<-frozen]),("ranked",bindResultJSON ranked),("no_prior",bindResultJSON noPrior)])
    let pred=brProgram ranked >>= \p->either (const Nothing) Just (runBoundOutputProgram p (inp 2 True))
        predOff=brProgram noPrior >>= \p->either (const Nothing) Just (runBoundOutputProgram p (inp 2 True))
        heldOk=pred==Just (target 2)
    writeFile (out++"/referent-heldout-"++show s++".json") (jobj [("input",show (rows (inp 2 True))),("output",show (rows (target 2))),("prior_correct",jbool heldOk),("no_prior_correct",jbool (predOff==Just (target 2)))])
    r5<-check "TrainEquivalentDifferentDependencies" (brStatus ranked==InputProgramTrainExact && heldOk && any (any (isInfixOf "SmallestObject") . hbAlternatives) (brHoles ranked))
    let cross=fixture SharedHoleCoupling s; cr=solve cfg cross
    r6<-check "NecessaryCrossObjectDependency" (brStatus cr==InputProgramTrainExact && exactHeld cross cr)
    let literal=fixture ConstantColourFirst s; lr=solve cfg literal
    r7<-check "ConstantShouldStayLiteral" (exactHeld literal lr && null [h | h<-brHoles lr,hbType h==HColour])
    let alt=fixture AlternativeOutputASTNeeded s; ar=solve cfg alt
    r8<-check "CasePermutationAndRoleAmbiguity" (brStatus ar==InputProgramTrainExact && brSkeletonTried ar>1)
    -- Actual Filter excludes an out-of-canvas shell. Testing the unfiltered
    -- source first would incorrectly reject this executable program.
    let g=grid 14 12 (rect 4 4 (2+s) 2 2++rect 0 0 1 1 7)
        mp=MapProgram (ColourIs LegacyView 2) [KeepSource SourceColour,ShellAround 1 (ConstColour 3)] CanvasAsInput (BgFixed 0)
        y=either error id (runMapProgram mp g)
        ps=[(g,y)]; ctx=[inputCtx g]
    r9<-check "MapFilterScopeSafety" (mandatoryConflict ps ctx mp==Nothing && isJust (mandatoryConflict ps ctx mp {mpSource=AllObjects LegacyView}))
    r10<-check "MapComposablePrefix" (mandatoryConflict ps ctx mp {mpComponents=[KeepSource SourceColour]}==Nothing && runMapProgram mp g==Right y && runMapProgram mp {mpComponents=[KeepSource SourceColour]} g/=Right y)
    let bad=mp {mpComponents=[KeepSource SourceColour,FillBBox 0 SourceColour]}
    r11<-check "MapOverlapMustReject" (isJust (mandatoryConflict ps ctx bad) && either (const True) (const False) (runMapProgram bad g))
    let other=mp {mpSource=ColourIs (BackgroundView NoBackground) 2}
    r12<-check "MapSharedColourDifferentView" (runMapProgram mp g==runMapProgram other g && mpSource mp/=mpSource other)
    let limited=fitMapWith True 0 0 ps
    r13<-check "BudgetTruncatedNotExhausted" (mfTruncated limited && mfBudgetUsed limited==0 && mfCandidates limited>0)
    let (universe,_)=candidatesWith False ps ctx
        (legacyUniverse,_)=candidates ps ctx
        legacySet=S.fromList legacyUniverse
        -- A deliberately small, completely enumerated grammar slice; all
        -- source/filter scopes retained; bounded component count/canvas/bg.
        small=[p | p<-universe,length (mpComponents p)<=2,mpCanvas p==CanvasAsInput,mpBg p==BgFixed 0]
        naive=[p | p<-small,runMapProgram p g==Right y]
        pruned=[p | p<-small,mandatoryConflict ps ctx p==Nothing,runMapProgram p g==Right y]
        legacyAccepted=[p | p<-small,S.member p legacySet,runMapProgram p g==Right y]
        both=[p | p<-legacyAccepted,mandatoryConflict ps ctx p==Nothing]
    writeFile (out++"/map-universe-"++show s++".json") (jobj [("input",show (rows g)),("output",show (rows y)),("programs",jarr (map mapProgramJSON small)),("legacy_pass",jarr (map mapProgramJSON (filter (`S.member` legacySet) small))),("new_rejected",jarr (map mapProgramJSON [p | p<-small,isJust (mandatoryConflict ps ctx p)])),("accepted_off",jarr (map mapProgramJSON naive)),("accepted_on",jarr (map mapProgramJSON pruned))])
    r14<-check "FixedMapUniverseDifferential" (sort naive==sort pruned && sort naive==sort legacyAccepted && sort naive==sort both && not (null naive))
    pure [r1,r2,r3,r4,r5,r6,r7,r8,r9,r10,r11,r12,r13,r14]
  writeFile (out++"/e51-mechanisms.json") (jobj [("seeds",show [1::Int,2,3]),("incremental_minimal_lift",jstr "NotImplemented"),("rows",jarr [jobj [("family",jstr f),("seed",show s),("pass",jbool ok)] | (f,s,ok)<-rows])])
  unless (all (\(_,_,ok)->ok) rows) (error "E51 mechanism failure; inspect JSON and log")
  putStrLn ("PASS all "++show (length rows)++" E51 mechanism instances")
  regression<-forM instancesB $ \i->do
    let r=solve cfg i; ex=expectedB (ibFamily i)
        ok=(brStatus r==InputProgramTrainExact)==(exStatus ex==InputProgramTrainExact) && exactHeld i r==exHeldout ex
    putStrLn ((if ok then "PASS " else "FAIL ")++"E5 mechanism under E51: "++show (ibFamily i,ibSeed i)++" "++show (brStatus r,exactHeld i r))
    pure (i,r,ok)
  writeFile (out++"/e5-under-e51.json") (jarr [jobj [("family",jstr (show (ibFamily i))),("seed",show (ibSeed i)),("pass",jbool ok),("heldout_exact",jbool (exactHeld i r)),("binding",bindResultJSON r)] | (i,r,ok)<-regression])
  unless (all (\(_,_,ok)->ok) regression) (error "E5 heldout regression under E51")
