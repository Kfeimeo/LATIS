-- LATIS Stage F0: evidence writers.  Three kinds of evidence are kept apart:
--   ObservedAppearanceMatch / SetMatchWitness   induction-time signals (bags)
--   ExecutableSelectWitness                     an input-executable selector that
--                                               selected the sets used by a
--                                               complete train-exact program
--   the witness chain of the frozen program     GroupObserved -> Selector ->
--                                               Relation -> Order -> Placement
--                                               -> Render, replayed per case
-- Training targets appear ONLY in the `exact` flags of the witness chain.
module Synthesis.Collection.Construct.Evidence
  ( constructResultJSON, witnessChainJSON, familyJSON, selectionJSON, dagJSON
  ) where

import Latent.Grid
import Synthesis.Collection.Geometry.View (viewText)
import Synthesis.Collection.Construct.Types
import Synthesis.Collection.Construct.Predicate
import Synthesis.Collection.Construct.Program
import Synthesis.Collection.Construct.Search
import Synthesis.Collection.Diagnostics (jstr, jobj, jarr, jbool, jmaybe)
import qualified Data.Map.Strict as M

familyJSON :: FamilyStats -> String
familyJSON f=jobj [("family",jstr (fsFamily f)),("status",jstr (if fsImplemented f then "Implemented" else "NotImplemented")),("generated",show (fsGenerated f)),("evaluated",show (fsEvaluated f))
  ,("prefix_rejected",show (fsPrefixRejected f)),("fits",show (fsFits f)),("first_fit_position",jmaybe show (fsFirstFit f)),("first_fit_global_position",jmaybe show (fsFirstFitGlobal f))
  ,("budget_truncated",jbool (fsTruncated f)),("rejections",jobj [(k,show n) | (k,n)<-M.toList (fsRejections f)]),("dag_pruned_selections",show (fsDagPruned f))
  ,("unit",jstr "generated = complete programs offered to the scheduler; evaluated = complete programs executed on the training inputs (each up to n renders); prefix_rejected = sound derivations that no program with the prefix is train-exact")]

selectionJSON :: SelectionRecord -> String
selectionJSON s=jobj [("view",jstr (viewText (srView s))),("predicate",jstr (predText (srPred s))),("predicate_ast",predJSON (srPred s)),("counts",jarr (map show (srCounts s)))
  ,("bags",jarr (map bagSummaryJSON (srBags s))),("observed_appearance_match",jbool (srGroupObserved s)),("executable_select_witness",jbool (srNonEmpty s))
  ,("unique",jobj [(show sel,jbool ok) | (sel,ok)<-srUnique s]),("dag_pruned",jmaybe jstr (srDagPruned s))
  ,("note",jstr "observed_appearance_match is induction evidence only; the frozen program never stores it")]

dagJSON :: ConstructResult -> String
dagJSON r=jobj [("nodes",jarr [jstr (predText p) | p<-nodes]),("proven_edges",jarr (map (edgeJSON 3) (crEdges r))),("pruned_selections",show (crDagPruned r))
  ,("observational_buckets",jarr [jobj [("signature",jarr (map show (srCounts s))),("members",jarr [jstr (predText (srPred t)++"@"++viewText (srView t)) | t<-crSelections r, srCounts t==srCounts s, srBags t==srBags s])] | s<-representatives])
  ,("bucket_key",jstr "per-case object counts and appearance summaries (colour, pixels, bbox, multiplicity) of the training selections")
  ,("complete_program_order",jstr "NotImplemented: no semantic order between complete programs is claimed (Unknown/incomparable)")
  ,("note",jstr "edges are logical implications over the predicate semantics with a rule proof and a bounded exhaustive model check; equal training signatures are buckets for caching only, never edges")]
  where nodes=M.keys (M.fromList [(srPred s,()) | s<-crSelections r])
        representatives=M.elems (M.fromList [((srCounts s,srBags s),s) | s<-crSelections r, not (null (srCounts s))])

-- Per-case replay of a program: the chain and the exact flag (the only place a target is read).
witnessChainJSON :: ConstructProgram -> [(Grid,Grid)] -> String
witnessChainJSON p pairs=jarr [ case runConstruct p x of
    Left e->jobj [("pair_index",show j),("error",jstr (errorText e)),("exact",jbool False)]
    Right ex->jobj [("pair_index",show j),("chain",executionJSON ex),("exact",jbool (exGrid ex==y))]
  | (j,(x,y))<-zip [0::Int ..] pairs ]

constructResultJSON :: [(Grid,Grid)] -> ConstructResult -> String
constructResultJSON pairs r=jobj
  [("status",jstr (statusTextF0 (crStatus r))),("reason",jstr (crReason r)),("prediction_ready",jbool (crStatus r==ConstructTrainExact))
  ,("program",jmaybe programJSON (crProgram r)),("program_kind",jstr (maybe "none" programKind (crProgram r)))
  ,("alternatives",jarr [jobj [("executed_index",show i),("program",programJSON (caProgram c)),("cost",show (caCost c)),("evidence",jarr (map jstr (caEvidence c)))] | (i,c)<-crFits r])
  ,("families",jarr (map familyJSON (crFamilies r)))
  ,("executed",show (crEvaluated r)),("generated",show (crGenerated r)),("prefix_rejected",show (crPrefixRejected r)),("renders",show (crRenders r)),("selection_evaluations",show (crSelectionEvals r))
  ,("budget_truncated",jbool (crTruncated r)),("first_fit_index",jmaybe show (crFirstFitIndex r)),("first_fit_family",jmaybe jstr (crFirstFitFamily r))
  ,("legal_views",jarr [jstr (viewText v) | v<-crViews r]),("selections",jarr (map selectionJSON (crSelections r)))
  ,("observed_appearance_matches",show (crObservedMatches r)),("executable_selectors",show (crExecutableSelectors r))
  ,("abstraction_dag",dagJSON r)
  ,("visit_order",jarr [jobj [("executed_index",show i),("family",jstr f),("text",jstr t)] | (i,f,t)<-crVisitOrder r])
  ,("reject_samples",jarr [jobj [("family",jstr f),("program",jstr t),("reason",jstr why)] | (f,t,why)<-crRejectSamples r])
  ,("witness_chain",maybe "[]" (\p->witnessChainJSON p pairs) (crProgram r))
  ,("config",jobj [("schedule",jstr (show (ccSchedule (crConfig r)))),("relation_axis",jbool (ccRelationAxis (crConfig r))),("set_observation",jbool (ccSetObservation (crConfig r))),("semantic_dag",jbool (ccSemanticDAG (crConfig r)))
     ,("program_budget",show (ccProgramBudget (crConfig r))),("prefix_budget_per_family",show (ccPrefixBudget (crConfig r))),("max_gap",show (ccMaxGap (crConfig r))),("max_conjunctions",show (ccMaxConjunctions (crConfig r))),("alternatives",show (ccAlternatives (crConfig r))),("alternative_window",show (ccAlternativeWindow (crConfig r))),("priority_slice_percent",show (ccPrioritySlice (crConfig r)))])
  ,("cases",show (crCases r))
  ,("exhaustiveness",jstr (if crTruncated r then "ProvenNotExhausted" else if crStatus r==NoFitInBoundedGrammar then "ProvenExhausted(implemented families, bounded predicate universe, gaps 0..maxGap)" else "Unknown"))
  ,("note",jstr "the frozen program is executed from one input grid; observed bags, output dims and residual colours were induction-time constraints only")]
