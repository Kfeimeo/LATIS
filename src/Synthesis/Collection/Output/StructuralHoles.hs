-- E51: occurrence-level provenance. No training signature is an equivalence key.
module Synthesis.Collection.Output.StructuralHoles
  ( Occurrence(..), occurrences, semanticSort, structuralKey, splitSkeleton, couplingJSON ) where

import Synthesis.Collection.Output.Template
import Synthesis.Collection.Output.Induce (Skeleton(..))
import Synthesis.Collection.Diagnostics (jstr,jobj,jarr,jbool)
import qualified Data.Map.Strict as M
import Data.List (isSuffixOf, isPrefixOf, nub, foldl')

data Occurrence = Occurrence { ocPath :: String, ocHole :: HoleId, ocOffset :: Int, ocType :: HoleType } deriving (Eq,Ord,Show)

-- Paths label roles in an already aligned template, never re-align raster objects.
mapSlots :: (String -> IntExpr -> IntExpr) -> (String -> ColourExpr -> ColourExpr) -> SceneT -> SceneT
mapSlots fi fc sc = TCanvas (fi "canvas/width" (stW sc)) (fi "canvas/height" (stH sc)) bg
  [coll ("object"++show i) c | (i,c)<-zip [0::Int ..] (stObjects sc)]
  where
    bg=case stBg sc of
      BgHole h->case fc "canvas/background" (CHole h) of CHole k->BgHole k; CLit c->BgLit c
      b->b
    sh p s=case s of
      TRect a b c d->case [fi (p++"/rect/"++show k) e | (k,e)<-zip [0::Int ..] [a,b,c,d]] of [a',b',c',d']->TRect a' b' c' d'; _->s
      TUnion l r->TUnion (sh (p++"/left") l) (sh (p++"/right") r)
      TDiff l r->TDiff (sh (p++"/minuend") l) (sh (p++"/subtrahend") r)
    ob p o=TPlace (sh (p++"/shape") (otShape o)) (fc (p++"/colour") (otColour o)) (fi (p++"/x") (otX o)) (fi (p++"/y") (otY o))
    coll p (TSingle o)=TSingle (ob p o)
    coll p (TRepeat o n (dx,dy))=TRepeat (ob p o) (fi (p++"/count") n) (fi (p++"/dx") dx,fi (p++"/dy") dy)

occurrences :: SceneT -> [Occurrence]
occurrences sc = ints "canvas/width" (stW sc)++ints "canvas/height" (stH sc)++bg++concat
  [coll ("object"++show i) c | (i,c)<-zip [0::Int ..] (stObjects sc)]
  where
    ints p (IHole h)=[Occurrence p h 0 HInt]; ints p (IOff h d)=[Occurrence p h d HInt]; ints _ _=[]
    cols p (CHole h)=[Occurrence p h 0 HColour]; cols _ _=[]
    bg=case stBg sc of BgHole h->cols "canvas/background" (CHole h); _->[]
    sh p s=case s of TRect a b c d->concat [ints (p++"/rect/"++show k) e | (k,e)<-zip [0::Int ..] [a,b,c,d]]; TUnion l r->sh (p++"/left") l++sh (p++"/right") r; TDiff l r->sh (p++"/minuend") l++sh (p++"/subtrahend") r
    ob p o=sh (p++"/shape") (otShape o)++cols (p++"/colour") (otColour o)++ints (p++"/x") (otX o)++ints (p++"/y") (otY o)
    coll p (TSingle o)=ob p o
    coll p (TRepeat o n (dx,dy))=ob p o++ints (p++"/count") n++ints (p++"/dx") dx++ints (p++"/dy") dy

semanticSort :: Occurrence -> String
semanticSort o
  | ocType o==HColour = if ocPath o=="canvas/background" then "BackgroundColour" else "Colour"
  | ocPath o=="canvas/width" = "LengthX"
  | ocPath o=="canvas/height" = "LengthY"
  | "/rect/0" `isSuffixOf` p || "/rect/2" `isSuffixOf` p = "ObjectLocalBoundX"
  | "/rect/1" `isSuffixOf` p || "/rect/3" `isSuffixOf` p = "ObjectLocalBoundY"
  | "/x" `isSuffixOf` p = "AbsoluteCoordX"
  | "/y" `isSuffixOf` p = "AbsoluteCoordY"
  | "/dx" `isSuffixOf` p = "LengthX"
  | "/dy" `isSuffixOf` p = "LengthY"
  | otherwise = "Count"
  where p=ocPath o

-- This is a restricted interpretation, not an inference of universal equality
-- from a sample. A square constructor is expressible as identical X/Y terms.
-- Within a single object's shape, preserve explicit axis offsets (including
-- shell inner/outer bounds); never transfer that constraint to another role.
structuralKey :: SceneT -> Occurrence -> String
structuralKey sc o
  | p `elem` ["canvas/width","canvas/height"] && stW sc==stH sc = "canvas/SquareWitness"
  | "/shape/" `contains` p && squareRole = role++"/shape/SquareWitness"
  | "/shape/" `contains` p && shellRole = role++"/shape/ShellOffsetWitness/"++semanticSort o
  | otherwise = p
  where
    p=ocPath o; role=takeWhile (/='/') p
    squareRole=or [square (otShape ob) | (i,c)<-zip [0::Int ..] (stObjects sc), role=="object"++show i, let ob=case c of TSingle a->a; TRepeat a _ _->a]
    shellRole=or [shell (otShape ob) | (i,c)<-zip [0::Int ..] (stObjects sc), role=="object"++show i, let ob=case c of TSingle a->a; TRepeat a _ _->a]
    square (TRect a b c d)=a==b && c==d
    square (TDiff l r)=square l && square r
    square _=False
    shell (TDiff (TRect (ILit 0) (ILit 0) w h) (TRect (ILit k) (ILit j) iw ih))=k>=1 && k==j && iw==shift w (-k) && ih==shift h (-k)
    shell _=False
    shift (ILit n) d=ILit (n+d)
    shift (IHole h) d=if d==0 then IHole h else IOff h d
    shift (IOff h k) d=if k+d==0 then IHole h else IOff h (k+d)
    contains needle hay=any (isPrefixOf needle) (tails hay)
    tails []=[[]]; tails x@(_:xs)=x:tails xs

splitSkeleton :: Skeleton -> Skeleton
splitSkeleton sk = sk {skScene=sc',skBindings=bs,skHoles=hs,skRenderOk=checks,skCost=costBreakdown (length bs) 0 1 [cbIndependent (skCost sk)] sc'}
  where
    sc=skScene sk; os=occurrences sc
    groups=nub [(ocHole o,structuralKey sc o) | o<-os]
    assign=M.fromList (zip groups [0..])
    base=M.fromList [(g,ocOffset (head [o | o<-os,(ocHole o,structuralKey sc o)==g])) | g<-groups]
    group p h ty=(h,structuralKey sc (Occurrence p h 0 ty))
    newId p h ty=assign M.! group p h ty
    -- Rebase a split root at its first actual occurrence. Otherwise a position
    -- formerly expressed as width-4 would require a new X+4 input operator even
    -- though the existing X atom already expresses that position exactly.
    ri p e=case e of
      IHole h->rebuild p h 0
      IOff h d->rebuild p h d
      _->e
    rebuild p h d=let g=group p h HInt; delta=d-base M.! g; nh=assign M.! g in if delta==0 then IHole nh else IOff nh delta
    rc p e=case e of CHole h->CHole (newId p h HColour); _->e
    sc'=mapSlots ri rc sc
    bs=[(k,M.fromList [(nh,b M.! old+base M.! g) | (g@(old,_),nh)<-M.toList assign]) | (k,b)<-skBindings sk]
    hs=[let reps=[o | o<-os, ocHole o==old,structuralKey sc o==key]; o=head reps
        in HoleInfo nh (ocType o) (ocPath o) [(k,b M.! nh) | (k,b)<-bs]
           ["RestrictedStructuralInterpretation: "++key,"offsets preserved from original occurrence; observations establish CaseAgreement only"] (length reps) "OutputObserved" "NotAttempted"
       | ((old,key),nh)<-M.toList assign]
    checks=[(k,fmap rdGrid (renderScene sc' b)==fmap rdGrid (renderScene sc old)) | ((k,b),(_,old))<-zip bs (skBindings sk)]

couplingJSON :: Skeleton -> String
couplingJSON sk=jarr [jobj [("hole",show (hiId h)),("observed_values_by_training_case",jarr [show v | (_,v)<-hiValues h])
  ,("coupling_class",jstr (if length keys<=1 then "StructuralGroundedInRestrictedInterpretation" else "ObservedOnly"))
  ,("evidence_of_equality",jstr (if length keys<=1 then "identical root/explicit offsets within the declared role or Square template; no unseen-output claim" else "CaseAgreement only; independent split roots retained"))
  ,("occurrences",jarr [jobj [("role_path",jstr (ocPath o)),("semantic_sort",jstr (semanticSort o)),("frame",jstr (semanticSort o)),("structural_role_id",jstr (structuralKey sc o)),("offset",show (ocOffset o))] | o<-os,ocHole o==hiId h])
  ,("split_required_for_structural_grounding",jbool (length keys>1))] | h<-skHoles sk,let keys=nub [structuralKey sc o | o<-os,ocHole o==hiId h]]
  where sc=skScene sk;os=occurrences sc
