-- Stage F1 mechanism tasks: frozen synthetic generators for the typed Scene
-- search with the fixed Shape algebra.  Every instance has 3 training pairs
-- (1 for InsufficientEvidence) and 1 heldout pair; the heldout OUTPUT is read
-- only by the scorer AFTER `runProgram` has produced a prediction from the
-- heldout INPUT alone.  Expectations are frozen here per F1-only configuration
-- (train exact, heldout exact or not asserted, one family-specific extra
-- predicate); F1_Base (= F0_Integrated: F0 families + E5 + old paths) and the
-- integrated F1 configurations are reported alongside and never define success.
--
-- Seeds 1..3 are the development set used while the language was written;
-- `--seeds 4,5,6` generates a disjoint evaluation set from the same frozen
-- generators.  Generators never call the solver: outputs are produced by the
-- generator's own pixel rules.
module ARC.F1Mechanism
  ( FamilyF1(..), InstanceF1(..), ExpectF1(..), instancesF1, expectF1, runMechanismF1, f1MechanismConfigs
  ) where
import Synthesis.Collection.Front
import Synthesis.Collection.Construct.F1Search
import Synthesis.Collection.Construct.F1Lang (f1Text)
import Synthesis.Collection.Construct.Program (ConstructProgram(..), Constructor(..), programJSON)
import ARC.StageDEvaluate (configByNameD)
import ARC.StageAEvaluate (trainExactOf)
import ARC.Dataset (Task(..), TestPair(..))
import ARC.Evaluate (jsonString)
import ARC.InducedR1Evaluate (objectJSON, arrayJSON, boolJSON)
import Latent.Grid
import Control.Exception (evaluate)
import Control.Monad (forM)
import GHC.Clock (getMonotonicTimeNSec)
import System.Directory (createDirectoryIfMissing)
import System.FilePath ((</>))
import System.Timeout (timeout)
import Data.Maybe (isJust, fromMaybe)
import Data.List (isInfixOf, nub)
import qualified Data.Map.Strict as M

data FamilyF1
  = MulScale | MulTile | SetKronecker | PeriodicTileFactor | HoleFill | UnionOverlap | Mono8Crop | MapEachCount
  | TiedAST | NonMinimal | PixelEquivalence | OddCentre | EvenCentreNegative | ProjectionAlign
  | SelectionAmbiguityNegative | OrderAmbiguityNegative | InsufficientEvidence
  deriving (Eq,Ord,Show,Enum,Bounded)
data InstanceF1 = InstanceF1 { i1Family :: FamilyF1, i1Seed :: Int, i1Train :: [(Grid,Grid)], i1Held :: (Grid,Grid) } deriving (Eq,Show)
data ExpectF1 = ExpectF1 { e1Exact :: Bool, e1Held :: Maybe Bool, e1Extra :: String } deriving (Eq,Show)

-- F1-only configurations whose expectations are frozen, and the reported ones.
f1MechanismConfigs :: [String]
f1MechanismConfigs=["F1_FullOnly","F1_ConstructOnly","F1_FullOnly_NoMul","F1_FullOnly_NoMono8","F1_FullOnly_NoRefinement","F1_Base","F1_Full"]

-- ---------------------------------------------------------------- deterministic choices

rnd :: Int -> Int -> Int -> Int
rnd s i k=let x=(s*1103515245+i*12345+k*2654435761+7) `mod` 2147483647 in (x*48271+k*16807+i) `mod` 2147483647
pick :: Int -> Int -> Int -> [a] -> a
pick s i k xs=xs !! (rnd s i k `mod` length xs)
-- n distinct colours from 1..9 (never 0), excluding `avoid`
colours :: Int -> Int -> Int -> [Int] -> [Int]
colours s i n avoid=take n (go 0 [])
  where go k acc | length acc>=n = acc
                 | otherwise = let c=1+rnd s i (100+k) `mod` 9 in go (k+1) (if c `elem` acc || c `elem` avoid then acc else acc++[c])

-- ---------------------------------------------------------------- grid helpers

grid :: Int -> Int -> Int -> [(Int,Int,Int)] -> Grid
grid w h bg cells=either (\e->error ("mechanism grid: "++e)) id (mkGrid [[maybe bg id (M.lookup (x,y) m) | x<-[0..w-1]] | y<-[0..h-1]])
  where m=M.fromList [((a,b),c) | (a,b,c)<-cells]
cellsOf :: Grid -> [(Int,Int,Int)]
cellsOf g=[(x,y,c) | (y,row)<-zip [0..] (rows g), (x,c)<-zip [0..] row]
at :: Int -> Int -> Int -> [(Int,Int)] -> [(Int,Int,Int)]
at x y c cs=[(x+a,y+b,c) | (a,b)<-cs]
solidC :: Int -> Int -> [(Int,Int)]
solidC w h=[(a,b) | a<-[0..w-1], b<-[0..h-1]]
ringC :: Int -> Int -> [(Int,Int)]
ringC w h=[(a,b) | (a,b)<-solidC w h, a==0 || b==0 || a==w-1 || b==h-1]
plusC :: Int -> Int -> Int -> [(Int,Int)]     -- arms a (left/right), b (up/down), thickness t
plusC a b t=nub ([(x,y) | x<-[0..2*a+t-1], y<-[b..b+t-1]]++[(x,y) | x<-[a..a+t-1], y<-[0..2*b+t-1]])
-- Kronecker product of two cell lists over frames (wa,ha) x (wb,hb)
kron :: (Int,Int) -> [(Int,Int)] -> (Int,Int) -> [(Int,Int)] -> [(Int,Int)]
kron _ as (wb,hb) bs=[(i*wb+u,j*hb+v) | (i,j)<-as, (u,v)<-bs]
overlay :: Grid -> [(Int,Int,Int)] -> Grid
overlay g extra=let Dimensions w h=dimensions g in grid w h 0 (cellsOf g++extra)
-- slot origins in a canvas (slot size s, count n): row-major
slots :: Int -> Int -> [(Int,Int)]
slots cols s=[(s*(k `mod` cols),s*(k `div` cols)) | k<-[0..8]]

-- ---------------------------------------------------------------- generators

instancesF1 :: [Int] -> [InstanceF1]
instancesF1 seeds=[mk f s | f<-[minBound..maxBound], s<-seeds]
  where
    mk f s=let cases=[gen f s i | i<-[0..3]]
               train=if f==InsufficientEvidence then take 1 cases else take 3 cases
           in InstanceF1 f s train (cases!!3)

gen :: FamilyF1 -> Int -> Int -> (Grid,Grid)
gen f s i=case f of
  MulScale->
    let (w,h)=pick s i 1 [(3,3),(3,2),(2,3),(4,3),(3,4)]; k=if odd s then 2 else 3
        pal=colours s i 3 []
        pat=patternCells s i w h pal
        inp=grid w h 0 pat
    in (inp,grid (w*k) (h*k) 0 [(x,y,c) | (a,b,c)<-pat, x<-[a*k..a*k+k-1], y<-[b*k..b*k+k-1]])
  MulTile->
    let (w,h)=pick s i 1 [(3,3),(3,2),(2,3),(2,2)]; (ta,tb)=if odd s then (2,3) else (3,2)
        pal=colours s i 3 []
        pat=patternCells s i w h pal
    in (grid w h 0 pat,grid (w*ta) (h*tb) 0 [(a+w*p,b+h*q,c) | (a,b,c)<-pat, p<-[0..ta-1], q<-[0..tb-1]])
  SetKronecker->
    let c=head (colours s i 1 []); cs=monoPattern s i
    in (grid 3 3 0 (at 0 0 c cs),grid 9 9 0 (at 0 0 c (kron (3,3) cs (3,3) cs)))
  PeriodicTileFactor->
    let tiles=[[(1,0),(0,1),(1,1),(2,1),(1,2)],ringC 3 3,[(0,0),(0,1),(0,2),(1,1),(2,0),(2,1),(2,2)]]
        tile=if i==3 then [(0,0),(1,0),(2,0),(1,1),(1,2)] else tiles!!((i+s) `mod` 3)
        (wa,ha)=pick s i 2 [(2,2),(3,2),(2,3)]
        [c,d]=colours s i 2 []
        (px,py)=(rnd s i 3 `mod` 3,rnd s i 4 `mod` 3)
        obj=at px py c (kron (wa,ha) (solidC wa ha) (3,3) tile)
    in (grid 14 14 0 (obj++[(12,13,d),(13,13,d)]),grid 3 3 0 (at 0 0 c tile))
  HoleFill->
    let n=[2,3,3,4]!!i; fill=pick s 99 0 [2,3,4,6,8]
        pal=colours s i n [fill]
        rings=[ at (ox+rnd s i (10+k) `mod` 2) (oy+rnd s i (20+k) `mod` 2) col (ringC (3+rnd s i (30+k) `mod` 2) (3+rnd s i (40+k) `mod` 2)) | (k,(ox,oy),col)<-zip3 [0..] (take n (slots 2 6)) pal ]
        inp=grid 12 12 0 (concat rings)
        holes=[(x,y,fill) | r<-rings, let xs=[x | (x,_,_)<-r]; ys=[y | (_,y,_)<-r], x<-[minimum xs+1..maximum xs-1], y<-[minimum ys+1..maximum ys-1]]
    in (inp,overlay inp holes)
  UnionOverlap->
    let n=[2,2,3,3]!!i; mark=pick s 98 0 [2,3,5,8]
        pal=colours s i n [mark]
        objs=[ (ox+1,oy+1,col,a,b,t) | (k,(ox,oy),col)<-zip3 [0..] (take n (slots 2 8)) pal, let t=1+rnd s i (50+k) `mod` 2; a=1+rnd s i (60+k) `mod` 2; b=1+rnd s i (70+k) `mod` 2 ]
        inp=grid 16 16 0 (concat [at x y col (plusC a b t) | (x,y,col,a,b,t)<-objs])
    in (inp,overlay inp (concat [at (x+a) (y+b) mark (solidC t t) | (x,y,_,a,b,t)<-objs]))
  Mono8Crop->
    let l=3+rnd s i 1 `mod` 3; down=odd (rnd s i 2); [a,b]=colours s i 2 []
        line=[(k,if down then k else l-1-k) | k<-[0..l-1]]
        (lx,ly)=(1+rnd s i 3 `mod` 2,1+rnd s i 4 `mod` 2)
        inp=grid 10 10 0 (at lx ly a line++[(7,8,b),(8,8,b)])
    in (inp,grid l l 0 (at 0 0 a line))
  MapEachCount->
    let n=[2,3,4,5]!!i; pal=colours s i n []
        shapes=[[(0,0),(0,1),(0,2),(1,2)],[(0,0),(1,0),(2,0),(1,1)],[(0,0),(2,0),(0,1),(1,1),(2,1)],[(0,0),(1,0),(1,1),(1,2)],[(0,1),(1,0),(1,1),(2,1)]]
        objs=[ (ox+1,oy+1,col,sh) | (k,(ox,oy),col)<-zip3 [0..] (take n (slots 3 5)) pal, let sh=shapes!!((k+s+i) `mod` 5) ]
        inp=grid 15 15 0 (concat [at x y col sh | (x,y,col,sh)<-objs])
    in (inp,overlay inp (concat [at x y col (solidC (1+maximum (map fst sh)) (1+maximum (map snd sh))) | (x,y,col,sh)<-objs]))
  TiedAST->
    let n=[2,3,3,3]!!i; mark=pick s 97 0 [2,5,8]
        pal=colours s i n [mark]
        objs=[ (ox+1,oy+1,col,w,h,cw,ch,corner) | (k,(ox,oy),col)<-zip3 [0..] (take n (slots 2 6)) pal
             , let w=3+rnd s i (10+k) `mod` 2; h=3+rnd s i (20+k) `mod` 2; cw=1+rnd s i (30+k) `mod` (w-1); ch=1+rnd s i (40+k) `mod` (h-1); corner=rnd s i (50+k) `mod` 4 ]
        cornerCells w h cw ch corner=[(a,b) | (a,b)<-solidC w h, inX a, inY b]
          where inX a=if corner `elem` [0,2] then a<cw else a>=w-cw
                inY b=if corner `elem` [0,1] then b<ch else b>=h-ch
        inp=grid 12 12 0 (concat [at x y col [p | p<-solidC w h, p `notElem` cornerCells w h cw ch corner] | (x,y,col,w,h,cw,ch,corner)<-objs])
    in (inp,overlay inp (concat [at x y mark (cornerCells w h cw ch corner) | (x,y,_,w,h,cw,ch,corner)<-objs]))
  NonMinimal->
    let n=[2,3,2,3]!!i; mark=pick s 96 0 [2,5,8]
        pal=colours s i n [mark]
        objs=[ (ox+1,oy+1,col,a,b) | (k,(ox,oy),col)<-zip3 [0..] (take n (slots 2 7)) pal, let a=1+rnd s i (10+k) `mod` 2; b=1+rnd s i (20+k) `mod` 2 ]
        inp=grid 14 14 0 (concat [at x y col (plusC a b 1) | (x,y,col,a,b)<-objs])
    in (inp,overlay inp (concat [at x y mark [p | p<-solidC (2*a+1) (2*b+1), p `notElem` plusC a b 1] | (x,y,_,a,b)<-objs]))
  PixelEquivalence->
    let n=[2,3,4,4]!!i; pal=colours s i n []
        pts=[ (ox+rnd s i (10+k) `mod` 2,oy+1+rnd s i (20+k) `mod` 3,col) | (k,(ox,oy),col)<-zip3 [0..] (take n (slots 2 6)) pal ]
        inp=grid 12 12 0 pts
    in (inp,overlay inp [(x+d,y,col) | (x,y,col)<-pts, d<-[1,2]])
  OddCentre->
    let n=[2,3,2,3]!!i; mark=pick s 95 0 [2,5]
        pal=colours s i n [mark]
        sq=[ (ox+rnd s i (10+k) `mod` 2,oy+rnd s i (20+k) `mod` 2,col,side) | (k,(ox,oy),col)<-zip3 [0..] (take n (slots 2 8)) pal, let side=pick s i (30+k) [1,3,5] ]
        inp=grid 16 16 0 (concat [at x y col (solidC side side) | (x,y,col,side)<-sq])
    in (inp,overlay inp [(x+side `div` 2,y+side `div` 2,mark) | (x,y,_,side)<-sq])
  EvenCentreNegative->
    let n=[2,3,2,3]!!i; mark=pick s 94 0 [2,5]
        pal=colours s i n [mark]
        sq=[ (ox+rnd s i (10+k) `mod` 2,oy+rnd s i (20+k) `mod` 2,col,side) | (k,(ox,oy),col)<-zip3 [0..] (take n (slots 2 8)) pal, let side=pick s i (30+k) [2,4,6] ]
        inp=grid 16 16 0 (concat [at x y col (solidC side side) | (x,y,col,side)<-sq])
    in (inp,overlay inp (concat [at (x+side `div` 2-1) (y+side `div` 2-1) mark (solidC 2 2) | (x,y,_,side)<-sq]))
  ProjectionAlign->
    let w=3+rnd s i 1 `mod` 2; h=2+rnd s i 2 `mod` 2; [a,b]=colours s i 2 []
        shape=[(x,y) | (x,y)<-solidC w h, not (x==w-1 && y==0)]
        (xx,xy)=(1,1+rnd s i 3 `mod` 2); (ux,uy)=(10+rnd s i 5 `mod` 2,9+rnd s i 4 `mod` 3)
        inp=grid 16 14 0 (at xx xy a shape++at ux uy b (solidC w 1))
    in (inp,overlay inp (at ux xy a shape))
  SelectionAmbiguityNegative->
    let [a,b]=colours s i 2 []
        l1=[(0,0),(0,1),(1,1)]; l2=[(1,0),(0,1),(1,1)]
        (left,right)=if odd (rnd s i 1) then (l1,l2) else (l2,l1)
        inp=grid 10 8 0 (at 2 3 a left++at 6 3 a right++[(5,6,b)])
    in (inp,grid 2 2 0 (at 0 0 a left))
  OrderAmbiguityNegative->
    let [a,b]=colours s i 2 []
        inp=grid 8 8 0 (at 3 1 a (solidC 2 2)++at 3 4 b (solidC 2 2))
        (first,second)=if a<b then (a,b) else (b,a)
    in (inp,grid 4 2 0 (at 0 0 first (solidC 2 2)++at 2 0 second (solidC 2 2)))
  InsufficientEvidence->
    let pal=colours s i 2 []
        pat=if i==0 then at 0 0 (head pal) (solidC 2 2) else at 0 0 (head pal) [(0,0),(1,1)]++at 0 0 (pal!!1) [(1,0),(0,1)]
    in (grid 2 2 0 pat,grid 4 4 0 [(x,y,c) | (a,b,c)<-pat, x<-[2*a,2*a+1], y<-[2*b,2*b+1]])

-- a random pattern with at least one background cell and every colour present
patternCells :: Int -> Int -> Int -> Int -> [Int] -> [(Int,Int,Int)]
patternCells s i w h pal=
  let raw=[(x,y,pick s i (200+x*7+y*13) (0:pal)) | x<-[0..w-1], y<-[0..h-1]]
      fixed=[ if (x,y)==(0,0) then (x,y,0) else if (x,y)==(w-1,h-1) then (x,y,head pal) else if (x,y)==(w-1,0) && length pal>1 then (x,y,pal!!1) else (x,y,c) | (x,y,c)<-raw ]
  in [(x,y,c) | (x,y,c)<-fixed, c/=0]

-- a 3x3 mono pattern with 3..7 cells, never full, never a single rectangle
monoPattern :: Int -> Int -> [(Int,Int)]
monoPattern s i=let cs=[(x,y) | x<-[0..2], y<-[0..2], odd (rnd s i (300+x*3+y)) || (x,y)==(1,1)]
                    cs'=if length cs<3 then [(0,0),(1,1),(2,2)]++[(0,2)] else if length cs>7 then take 6 cs else cs
                in nub cs'

-- ---------------------------------------------------------------- expectations (frozen)

-- (exact under: F1_FullOnly, F1_ConstructOnly, NoMul, NoMono8, NoRefinement), extra predicate key
table :: FamilyF1 -> ([Bool],String)
table f=case f of
  MulScale->([True,True,False,True,True],"scale_order")
  MulTile->([True,True,False,True,True],"tile_order")
  SetKronecker->([True,True,False,True,True],"uses_mul")
  PeriodicTileFactor->([True,False,False,True,True],"right_factor")
  HoleFill->([True,True,True,True,True],"keep_input")
  UnionOverlap->([True,False,True,True,True],"union_overlap")
  Mono8Crop->([True,False,True,False,True],"mono8")
  MapEachCount->([True,True,True,True,True],"heldout_more_bindings")
  TiedAST->([True,True,True,True,True],"tied_minimal_subtrahend")
  NonMinimal->([True,True,True,True,True],"non_minimal_queried")
  PixelEquivalence->([True,True,True,True,True],"pixel_merge")
  OddCentre->([True,False,True,True,True],"centre")
  EvenCentreNegative->([False,False,False,False,False],"no_fit")
  ProjectionAlign->([True,False,True,True,True],"projection_alignment")
  SelectionAmbiguityNegative->([False,False,False,False,False],"no_fit")
  OrderAmbiguityNegative->([False,False,False,False,False],"no_fit")
  InsufficientEvidence->([True,True,False,True,True],"train_fit_heldout_wrong")

expectF1 :: String -> FamilyF1 -> Maybe ExpectF1
expectF1 cfgName f=
  let (xs,extra)=table f
      idx=lookup cfgName (zip ["F1_FullOnly","F1_ConstructOnly","F1_FullOnly_NoMul","F1_FullOnly_NoMono8","F1_FullOnly_NoRefinement"] [0..])
  in fmap (\k->let ex=xs!!k in ExpectF1 ex (if f==InsufficientEvidence then Just False else Just ex) (if ex then extra else "no_fit")) idx

-- the family-specific extra predicate (F1 record + frozen program + heldout INPUT only)
extraHolds :: String -> String -> InstanceF1 -> Maybe F1Result -> Bool
extraHolds cfgName key ins mr=case mr of
  Nothing->False
  Just r->
    let txt=maybe "" f1Text (frProgram r)
        alts=[f1Text p | (_,p,_)<-frFits r]
        heldIn=fst (i1Held ins)
    in case key of
      "no_fit"->frProgram r==Nothing
      "scale_order"->"Mul(InCanvas(x), Rect(" `isInfixOf` txt
      "tile_order"->"Mul(Rect(" `isInfixOf` txt
      "uses_mul"->"Mul(" `isInfixOf` txt
      "right_factor"->"RightFactor(" `isInfixOf` txt
      "keep_input"->"base=KeepInput" `isInfixOf` txt
      "union_overlap"->"UnionOverlap(" `isInfixOf` txt
      "mono8"->"/8" `isInfixOf` txt
      "heldout_more_bindings"->"MapEach" `isInfixOf` txt && length (i1Train ins)==3
      "tied_minimal_subtrahend"->"Subtrahend(" `isInfixOf` txt && ssTiedMasks (frShape r)>0
      -- on-demand interpretation is part of the activated features: absent in F1_Construct, queried and answered otherwise
      "non_minimal_queried"->if cfgName=="F1_ConstructOnly" then ssNonMinRequests (frShape r)==0 else ssNonMinRequests (frShape r)>0 && ssNonMinSuccesses (frShape r)>0
      "pixel_merge"->if fcRefinement (frConfig r) then frMergedEquivalent r>0 else frMergedEquivalent r==0
      "centre"->"Centre(" `isInfixOf` txt
      "projection_alignment"->"Keep(Unique" `isInfixOf` txt
      "train_fit_heldout_wrong"->frStatus r==F1TrainExact && length alts>=1
      _->False

-- ---------------------------------------------------------------- runner

runMechanismF1 :: FilePath -> [String] -> [Int] -> IO ()
runMechanismF1 out names seeds=do
  createDirectoryIfMissing True out
  rowsOut<-forM (instancesF1 seeds) $ \ins->do
    let label=show (i1Family ins)++"-"++show (i1Seed ins)
        task=Task label (i1Train ins) [TestPair (fst (i1Held ins)) (Just (snd (i1Held ins)))]
    writeFile (out </> (label++".data.json")) (objectJSON
      [("seed_set",jsonString (if i1Seed ins<=3 then "development" else "evaluation"))
      ,("train",arrayJSON [objectJSON [("input",show (rows x)),("output",show (rows y))] | (x,y)<-i1Train ins])
      ,("heldout",objectJSON [("input",show (rows (fst (i1Held ins)))),("output",show (rows (snd (i1Held ins))))])])
    forM names $ \name->do
      cfg<-maybe (error ("unknown configuration "++name)) pure (configByNameD name)
      start<-getMonotonicTimeNSec
      let f=frontSearch SafeOnline cfg (i1Train ins)
      finished<-timeout 180000000 (evaluate (length (show f)))
      end<-getMonotonicTimeNSec
      let secs=fromIntegral (end-start)/1e9 :: Double
          g=graph f
          r=f1Run g
          prog=program f
          cp=prog >>= progConstruct
          kind=case prog of Nothing->"none"; Just p->case progConstruct p of Just c->programKindOf c; Nothing->if progBound p/=Nothing then "bound_output" else if progRegion p/=Nothing then "region_program" else "legacy"
          -- prediction from the heldout INPUT only; the heldout OUTPUT is read here, by the scorer, afterwards
          prediction=fmap (\p->runProgram p (fst (i1Held ins))) prog
          heldExact=prediction==Just (Right (snd (i1Held ins)))
          trainEx=trainExactOf task f
          ex=expectF1 name (i1Family ins)
          extra=maybe True (\e->extraHolds name (e1Extra e) ins r) ex
          matches=case ex of
            Nothing->Nothing
            Just e->Just (trainEx==e1Exact e && maybe True (==heldExact) (e1Held e) && extra && (not trainEx || maybe False ((==F1TrainExact) . frStatus) r))
          json=if not (isJust finished) then objectJSON [("family",jsonString (show (i1Family ins))),("seed",show (i1Seed ins)),("config",jsonString name),("status",jsonString "timeout")]
               else objectJSON [("family",jsonString (show (i1Family ins))),("seed",show (i1Seed ins)),("seed_set",jsonString (if i1Seed ins<=3 then "development" else "evaluation")),("config",jsonString name)
                 ,("status",jsonString (if trainEx then "train_exact" else "no_fit")),("train_exact",boolJSON trainEx),("seconds",show secs)
                 ,("program_kind",jsonString kind),("program",maybe "null" (jsonString . show) prog),("construct_program",maybe "null" programJSON cp)
                 ,("heldout_prediction_exact",boolJSON heldExact),("heldout_prediction",maybe "null" (either (jsonString . ("error: "++)) (show . rows)) prediction)
                 ,("expected",maybe "null" (\e->objectJSON [("train_exact",boolJSON (e1Exact e)),("heldout_exact",maybe "null" boolJSON (e1Held e)),("extra",jsonString (e1Extra e))]) ex)
                 ,("extra_holds",boolJSON extra),("matches_expectation",maybe "null" boolJSON matches)
                 ,("f1_status",maybe "null" (jsonString . f1StatusText . frStatus) r)
                 ,("f1_metrics",objectJSON [(k,show (metric k g)) | k<-f1MetricNames])
                 ,("f1",maybe "null" (f1ResultJSON (i1Train ins)) r)]
      writeFile (out </> (label++"-"++name++".json")) json
      putStrLn (label++" "++name++(if isJust finished then " train="++show trainEx++" kind="++kind++" f1="++maybe "off" (f1StatusText . frStatus) r++" held="++show heldExact++maybe "" (\m->" expect_ok="++show m) matches else " timeout"))
      pure json
  writeFile (out </> "matrix.json") (arrayJSON (map arrayJSON rowsOut))
  where programKindOf c=case cpConstructor c of SceneF1{}->"constructive_f1_scene"; SceneF1Layers{}->"constructive_f1_layers"; Pack{}->"constructive_group_pack"; Place{}->"constructive_select_place"

_unusedMech :: ()
_unusedMech=let _=(fromMaybe (0::Int)) in ()
