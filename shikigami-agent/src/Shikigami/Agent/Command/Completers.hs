-- | What Tab offers for the local plane's names: routine agents, declaration
-- files and waiting approval asks (docs/adr/0146).
--
-- A completer runs on every Tab press, so each one here lists one directory
-- and checks file types, and nothing else: it never opens a file, evaluates
-- Dhall, resolves configuration, opens a socket or a database, or starts a
-- process. 'offlineCompleter' is the only way this package builds one, so the
-- budget holds for all of them.
module Shikigami.Agent.Command.Completers
  ( -- * The budget
    CompletionBudget (..),
    defaultCompletionBudget,
    offlineCompleter,

    -- * The completers
    routineAgentCompleter,
    declarationFileCompleter,
    pendingApprovalCompleter,

    -- * Their listings, for tests
    routineAgentCandidates,
    declarationFileCandidates,
    pendingApprovalCandidates,
  )
where

import Control.Concurrent (forkIO, killThread, newEmptyMVar, putMVar, takeMVar)
import Control.Exception (SomeException, evaluate, try)
import Data.Aeson (object, (.=))
import Data.Aeson qualified as Aeson
import Data.ByteString.Lazy qualified as LazyBytes
import Data.List (isPrefixOf, isSuffixOf, sort)
import Data.Text (Text)
import Data.Time (getCurrentTime)
import GHC.Clock (getMonotonicTimeNSec)
import Options.Applicative (Completer, mkCompleter)
import Shikigami.Agent.Approval.LocalInbox (localInboxDirectory)
import Shikigami.Agent.Command.Routine (defaultAgentsDirectory)
import Shikigami.App.Cli.FrontDoor.Run (completionTraceVariable)
import Shikigami.Trust.LocalOperator.Grant (defaultStateDirectory)
import System.Directory (doesDirectoryExist, listDirectory)
import System.Environment (lookupEnv)
import System.FilePath (dropExtension, splitFileName, takeExtension, (</>))
import System.Posix.Files (getFileStatus, isDirectory, isRegularFile)
import System.Timeout (timeout)

-- | How long a completer may run and how much it may return.
data CompletionBudget = CompletionBudget
  { deadlineMilliseconds :: !Int,
    candidateLimit :: !Int
  }
  deriving stock (Eq, Show)

-- | 150 ms and 200 candidates: a Tab press that is felt as instant, and more
-- names than a shell shows without asking.
defaultCompletionBudget :: CompletionBudget
defaultCompletionBudget = CompletionBudget {deadlineMilliseconds = 150, candidateLimit = 200}

-- | Wrap an action that lists candidates for a prefix. The result is empty
-- when the action throws or misses the deadline, and is cut at the limit.
--
-- The action runs on its own thread and is abandoned at the deadline, so a
-- listing blocked in the file system cannot hold the shell. When
-- @SHIKIGAMI_COMPLETION_TRACE@ names a file, one JSON line is appended: the
-- completer's name, the candidate count, the elapsed milliseconds and whether
-- the deadline was hit. Never the prefix, which the person typed.
offlineCompleter :: Text -> CompletionBudget -> (String -> IO [String]) -> Completer
offlineCompleter name budget list = mkCompleter \prefix -> do
  started <- getMonotonicTimeNSec
  result <- newEmptyMVar
  worker <- forkIO do
    listed <- try @SomeException (list prefix >>= \candidates -> candidates <$ evaluate (sum (map length candidates)))
    putMVar result listed
  outcome <- timeout (budget.deadlineMilliseconds * 1000) (takeMVar result)
  killThread worker
  finished <- getMonotonicTimeNSec
  let candidates = case outcome of
        Just (Right listed) -> take budget.candidateLimit listed
        _ -> []
      missed = maybe True (const False) outcome
  trace name (length candidates) (fromIntegral (finished - started) `div` 1000000 :: Int) missed
  pure candidates

trace :: Text -> Int -> Int -> Bool -> IO ()
trace name count elapsed missed = do
  target <- lookupEnv completionTraceVariable
  case target of
    Nothing -> pure ()
    Just "" -> pure ()
    Just path -> do
      at <- getCurrentTime
      let line = object ["at" .= at, "completer" .= name, "candidates" .= count, "elapsedMs" .= elapsed, "deadlineHit" .= missed]
      _ <- try @SomeException (LazyBytes.appendFile path (Aeson.encode line <> "\n"))
      pure ()

-- | The routine agents in @$XDG_CONFIG_HOME/shikigami/agents@, by name. A
-- prefix that looks like a path is completed as a declaration file instead,
-- because @run AGENT@ also takes one.
routineAgentCompleter :: Completer
routineAgentCompleter = offlineCompleter "routine-agent" defaultCompletionBudget \prefix -> do
  agents <- defaultAgentsDirectory
  routineAgentCandidates agents prefix

-- | Directories (with a trailing @/@) and @.dhall@ files beside the prefix.
declarationFileCompleter :: Completer
declarationFileCompleter = offlineCompleter "declaration-file" defaultCompletionBudget declarationFileCandidates

-- | The asks waiting in the default local approval inbox, by review id.
pendingApprovalCompleter :: Completer
pendingApprovalCompleter = offlineCompleter "pending-approval" defaultCompletionBudget \prefix -> do
  state <- defaultStateDirectory
  pendingApprovalCandidates (localInboxDirectory state) prefix

routineAgentCandidates :: FilePath -> String -> IO [String]
routineAgentCandidates agents prefix
  | '/' `elem` prefix || ".dhall" `isSuffixOf` prefix = declarationFileCandidates prefix
  | otherwise = map dropExtension <$> regularFiles ".dhall" agents prefix

pendingApprovalCandidates :: FilePath -> String -> IO [String]
pendingApprovalCandidates inbox prefix = map dropExtension <$> regularFiles ".json" inbox prefix

declarationFileCandidates :: FilePath -> IO [String]
declarationFileCandidates prefix = do
  let (directory, partial) = splitFileName prefix
      -- splitFileName gives "./" for a bare name; show it only if typed.
      shown = if directory == "./" && not ("./" `isPrefixOf` prefix) then "" else directory
  entries <- entriesOf directory
  fmap concat . traverse (candidate shown directory) $ filter (partial `isPrefixOf`) entries
  where
    candidate shown directory entry = do
      kind <- fileKind (directory </> entry)
      pure case kind of
        Just Directory -> [shown <> entry <> "/"]
        Just Regular | takeExtension entry == ".dhall" -> [shown <> entry]
        _ -> []

-- | The regular files with this extension in a directory whose names start
-- with the prefix, by file name. Anything else, a directory, a FIFO, a
-- socket or a dangling link, is skipped by its status and never opened.
regularFiles :: String -> FilePath -> String -> IO [FilePath]
regularFiles extension directory prefix = do
  entries <- entriesOf directory
  let named = filter (\entry -> prefix `isPrefixOf` entry && takeExtension entry == extension) entries
  fmap concat . traverse (\entry -> (\kind -> [entry | kind == Just Regular]) <$> fileKind (directory </> entry)) $ named

entriesOf :: FilePath -> IO [FilePath]
entriesOf directory = do
  present <- doesDirectoryExist directory
  if present then sort <$> listDirectory directory else pure []

data FileKind = Regular | Directory
  deriving stock (Eq)

-- | A path's type, from @stat@, which reads metadata and opens nothing: a
-- link to an agent is that agent, and a dangling or looping link fails and
-- is skipped.
fileKind :: FilePath -> IO (Maybe FileKind)
fileKind path = do
  status <- try @SomeException (getFileStatus path)
  pure case status of
    Right found
      | isRegularFile found -> Just Regular
      | isDirectory found -> Just Directory
    _ -> Nothing
