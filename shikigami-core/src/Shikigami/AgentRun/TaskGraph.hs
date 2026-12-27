-- | The visible foreground path. Only this boundary knows private keys.
module Shikigami.AgentRun.TaskGraph
  ( Policy (..),
    Aliases,
    emptyAliases,
    Graph,
    view,
    project,
    terminal,
    expiry,
    Position (..),
    Edit (..),
    Frame (..),
    snapshot,
    change,
    apply,
  )
where

import Control.Monad (guard)
import Data.Aeson (ToJSON (..), Value, object, (.=))
import Data.List (sort, sortOn, (\\))
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Text qualified as T
import Data.Time (UTCTime)
import Shikigami.AgentRun.Explanation qualified as E
import Shikigami.AgentRun.Status qualified as S

data Policy = Local | Inspection deriving stock (Eq, Show)

data Aliases = Aliases !Integer !(Map.Map E.Key E.Key)

emptyAliases :: Aliases
emptyAliases = Aliases 1 Map.empty

newtype Graph = Graph E.Explanation deriving stock (Eq, Show)

view :: Graph -> E.Explanation
view (Graph e) = e

-- Walking from the root catches disconnected cycles, forks, duplicate keys
-- and dangling edges as well as excessive depth.
valid :: E.Explanation -> Bool
valid e = length keys <= 3 && walk e.root keys e.edges
  where
    keys = map (.key) e.nodes
    walk key remaining edges =
      key `elem` remaining && case filter ((== key) . (.waiting)) edges of
        [] -> remaining == [key] && null edges
        [edge] -> walk edge.dependency (remaining \\ [key]) (edges \\ [edge])
        _ -> False

project :: Policy -> Aliases -> E.Explanation -> Either E.Failure (Graph, Aliases)
project policy (Aliases counter live) e
  | e.coverage == E.Stale = Left E.Unavailable
  | not (valid e) || e.root.owner /= "shikigami.agent-run" || any invalid children = Left E.InvalidHistory
  | otherwise = Right (Graph projected, Aliases next refs)
  where
    children = filter (/= e.root) (map (.key) e.nodes)
    invalid k = k.owner `notElem` ["shikigami.execution", "shikigami.approval"]
    (next, refs) = Map.mapAccumWithKey allocate counter (Map.fromList [(k, ()) | k <- children, policy == Inspection])
    allocate i k () = case Map.lookup k live of
      Just ref -> (i, ref)
      Nothing -> (i + 1, k {E.identifier = "child-" <> T.pack (show i)})
    key k = Map.findWithDefault k k refs
    states = ["running", "retrying", "sleeping", "awaiting", "completed", "cancelled", "failed"]
    reasons = states <> ["accepted", "succeeded", "unknown", "unresolved effect", "waiting for background summary", "waiting for child", "approval expired", "approval pending"]
    safe allowed x
      | policy == Local || x `elem` allowed = x
      | otherwise = "unknown"
    node (E.Node k state reason deadline action) =
      E.Node (key k) (safe states state) (safe reasons reason) deadline do
        guard (policy == Local && e.coverage == E.Complete && k.owner == "shikigami.approval" && reason == "approval pending" && maybe False (> e.observedAt) deadline)
        action
    projected =
      e
        { E.nodes = sortOn (.key) (map node e.nodes),
          E.edges = sort [E.Edge (key a) (key b) | E.Edge a b <- e.edges]
        }

terminal :: Graph -> Bool
terminal (Graph e) = e.coverage /= E.Stale && e.lifecycle `elem` [S.Succeeded, S.Failed, S.Cancelled]

expiry :: Graph -> Maybe UTCTime
expiry (Graph e) = case [d | n <- e.nodes, isJust n.action, Just d <- [n.deadline]] of
  [] -> Nothing
  ds -> Just (minimum ds)

-- Explicit allowlist, including for nested edits. Never encode Explanation.
visibleNode :: E.Node -> Value
visibleNode (E.Node key state reason deadline action) =
  object (["key" .= key, "state" .= state, "reason" .= reason, "deadline" .= deadline] <> ["action" .= a | Just a <- [action]])

instance ToJSON Graph where
  toJSON (Graph e) =
    object
      [ "root" .= e.root,
        "observedAt" .= e.observedAt,
        "lifecycle" .= S.lifecycleText e.lifecycle,
        "coverage" .= e.coverage,
        "nodes" .= map visibleNode e.nodes,
        "edges" .= e.edges
      ]

data Position = Position {stream :: !T.Text, serial :: !Integer} deriving stock (Eq, Show)

data Edit = Edit
  { observedAt :: !UTCTime,
    lifecycle :: !S.RunLifecycle,
    coverage :: !E.Coverage,
    removeNodes :: ![E.Key],
    upsertNodes :: ![E.Node],
    removeEdges :: ![E.Edge],
    upsertEdges :: ![E.Edge]
  }
  deriving stock (Eq, Show)

data Frame = Snapshot !Position !Graph | Update !Position !Integer !Edit deriving stock (Eq, Show)

instance ToJSON Frame where
  toJSON frame = object (["version" .= (1 :: Int), "stream" .= p.stream, "sequence" .= p.serial] <> fields)
    where
      (p, fields) = case frame of
        Snapshot pos graph -> (pos, ["type" .= ("snapshot" :: T.Text), "graph" .= graph])
        Update pos base edit ->
          ( pos,
            [ "type" .= ("update" :: T.Text),
              "base" .= base,
              "observedAt" .= edit.observedAt,
              "lifecycle" .= S.lifecycleText edit.lifecycle,
              "coverage" .= edit.coverage,
              "removeNodes" .= edit.removeNodes,
              "upsertNodes" .= map visibleNode edit.upsertNodes,
              "removeEdges" .= edit.removeEdges,
              "upsertEdges" .= edit.upsertEdges
            ]
          )

snapshot :: (Position, Graph) -> Frame
snapshot = uncurry Snapshot

-- A clock-only read refreshes the snapshot for new viewers at the same position.
change :: (Position, Graph) -> Graph -> Maybe Frame
change (p, Graph a) graph@(Graph b)
  | a {E.observedAt = b.observedAt} == b = Nothing
  | a.root /= b.root || (b.coverage == E.Partial && (not (null removed) || not (null lost))) = Just (Snapshot next graph)
  | otherwise = Just (Update next p.serial (Edit b.observedAt b.lifecycle b.coverage removed (b.nodes \\ a.nodes) lost (b.edges \\ a.edges)))
  where
    next = Position p.stream (p.serial + 1)
    removed = map (.key) a.nodes \\ map (.key) b.nodes
    lost = a.edges \\ b.edges

apply :: Maybe (Position, Graph) -> Frame -> Maybe (Position, Graph)
apply _ (Snapshot p g) = Just (p, g)
apply Nothing Update {} = Nothing
apply (Just (old, previous@(Graph a))) frame@(Update p base edit) = do
  guard (p.stream == old.stream && base == old.serial && p.serial == base + 1 && edit.coverage /= E.Stale)
  let retained = [n | n <- a.nodes, n.key `notElem` (edit.removeNodes <> map (.key) edit.upsertNodes)]
      b =
        E.Explanation
          edit.lifecycle
          a.root
          edit.observedAt
          edit.coverage
          (sortOn (.key) (retained <> edit.upsertNodes))
          (sort ((a.edges \\ edit.removeEdges) <> edit.upsertEdges))
  guard (valid b && change (old, previous) (Graph b) == Just frame)
  pure (p, Graph b)
