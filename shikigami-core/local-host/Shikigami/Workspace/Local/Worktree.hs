-- | Where a local-operator run works in a repository.
--
-- Under 'SeparateWorktree' a run gets its own Git worktree on a run branch,
-- both derived from the run and the repository, so one run may hold a
-- worktree in each of several repositories and reopening returns the same
-- one. A branch at another commit or a root on another branch is refused,
-- never reset. Under 'InPlace' the run works in the checkout on its current
-- branch: the tree must be clean, @HEAD@ must not be detached, and an
-- exclusive lock keeps a second run out until the first releases it.
module Shikigami.Workspace.Local.Worktree
  ( RunWorktree (..),
    WorktreeError (..),
    renderWorktreeError,
    openRunWorktree,
    InPlaceState (..),
    inspectInPlace,
    releaseRunWorktree,
    worktreeOpenedEntry,
    gitIn,
    gitBytes,

    -- * A separate worktree at a given base, for the machine daemon
    GitOptions (..),
    noGitOptions,
    gitWith,
    WorktreeAt (..),
    openWorktreeAt,
    repositoryDirectory,
  )
where

import Control.Exception (IOException, try)
import Data.Aeson (object, (.=))
import Data.Bifunctor (first)
import Data.ByteString qualified as ByteString
import Data.Char (isAlphaNum, isHexDigit)
import Data.Functor ((<&>))
import Data.Text (Text)
import Data.Text qualified as Text
import Keiro.Workflow (WorkflowId, unWorkflowId)
import Shikigami.Agent.Name (AgentName, agentNameText)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Record (RecordEntry, mkRecordEntry, mkRecordKind, recordErrorText)
import Shikigami.Repository (RepositoryId, repositoryIdText)
import Shikigami.Trust.LocalOperator.Approvals (LocalRepository, WorkspacePlacement (..))
import Shikigami.Workspace.Launch (WorktreeRoot, worktreeRoot, worktreeRootPath)
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, removeFile)
import System.Exit (ExitCode (..))
import System.FilePath (takeDirectory, (</>))
import System.IO (IOMode (WriteMode), hPutStr, withFile)
import System.Posix.Files (fileExist)
import System.Posix.IO (OpenFileFlags (..), OpenMode (WriteOnly), closeFd, defaultFileFlags, openFd)
import System.Process (CreateProcess (..), StdStream (..), proc, readProcessWithExitCode, waitForProcess, withCreateProcess)

-- | Where one run works in one repository.
data RunWorktree = RunWorktree
  { repository :: !RepositoryId,
    source :: !FilePath,
    root :: !WorktreeRoot,
    branch :: !Text,
    -- | The commit the run started from: the undo point.
    base :: !Text,
    placement :: !WorkspacePlacement,
    suffix :: !Text
  }
  deriving stock (Eq, Show)

data WorktreeError
  = BaseUnresolvable !Text
  | BranchNameInvalid !Text
  | WorktreeConflict !Text
  | CheckoutDirty
  | DetachedHead
  | CheckoutLocked !Text
  | GitFailed !Text
  deriving stock (Eq, Show)

renderWorktreeError :: WorktreeError -> Text
renderWorktreeError = \case
  BaseUnresolvable detail -> "the approved base does not name a commit: " <> detail
  BranchNameInvalid branch -> "the run branch name is not valid: " <> branch
  WorktreeConflict detail -> "the run worktree conflicts with existing state (it is never reset): " <> detail
  CheckoutDirty -> "the checkout has uncommitted changes; an in-place run needs a clean tree"
  DetachedHead -> "the checkout's HEAD is detached; an in-place run needs a current branch"
  CheckoutLocked run -> "another run (" <> run <> ") holds this checkout"
  GitFailed detail -> "git failed: " <> Text.take 256 detail

-- | Options placed before every Git subcommand; the local-operator tools
-- pass none.
newtype GitOptions = GitOptions [Text]
  deriving stock (Eq, Show)

noGitOptions :: GitOptions
noGitOptions = GitOptions []

-- | A separate worktree on the branch @shikigami/<agent>/<key>@, at the
-- commit @base@ names in @source@'s object store.
data WorktreeAt = WorktreeAt
  { stateDirectory :: !FilePath,
    agent :: !AgentName,
    -- | Letters, digits and @-@ only: it names the branch and a directory.
    key :: !Text,
    repository :: !RepositoryId,
    source :: !FilePath,
    -- | A commit or a reference, resolved with @rev-parse@.
    base :: !Text,
    git :: !GitOptions
  }

-- | Open or reopen a separate worktree. A new one is created from the
-- commit's tree with its own index, so nothing uncommitted in the source
-- reaches it. A branch at another commit or a root on another branch is
-- refused, never reset. Reopened, its base is where its branch started.
openWorktreeAt :: WorktreeAt -> IO (Either WorktreeError RunWorktree)
openWorktreeAt at
  | Text.null at.key || not (Text.all (\c -> isAlphaNum c || c == '-') at.key) = pure (Left (BranchNameInvalid at.key))
  | otherwise = do
      checked <- git at.source ["check-ref-format", "--branch", runBranch]
      commit <- git at.source ["rev-parse", "--verify", at.base <> "^{commit}"]
      case (checked, commit) of
        (Left _, _) -> pure (Left (BranchNameInvalid runBranch))
        (_, Left detail) -> pure (Left (BaseUnresolvable detail))
        (Right _, Right baseCommit) -> do
          let worktreeFrom resolved = RunWorktree {repository = at.repository, source = at.source, root = worktreeRoot rootPath, branch = runBranch, base = resolved, placement = SeparateWorktree, suffix = at.key}
              worktree = worktreeFrom baseCommit
          exists <- doesDirectoryExist rootPath
          if exists
            then
              git rootPath ["symbolic-ref", "--short", "HEAD"] <&&> \case
                current
                  | current == runBranch -> do
                      started <- git at.source ["merge-base", baseCommit, runBranch]
                      pure (first GitFailed started >>= Right . worktreeFrom)
                  | otherwise -> pure (Left (WorktreeConflict (Text.pack rootPath <> " is on " <> current)))
            else
              git at.source ["rev-parse", "--verify", "--quiet", "refs/heads/" <> runBranch] >>= \case
                Right _ -> pure (Left (WorktreeConflict ("branch " <> runBranch <> " exists without its worktree")))
                Left _ -> do
                  createDirectoryIfMissing True (takeDirectory rootPath)
                  added <- git at.source ["worktree", "add", "--quiet", "-b", runBranch, Text.pack rootPath, baseCommit]
                  pure (first GitFailed added >> Right worktree)
  where
    git = gitWith at.git
    runBranch = "shikigami/" <> agentNameText at.agent <> "/" <> at.key
    rootPath = at.stateDirectory </> "worktrees" </> repositoryDirectory at.repository </> Text.unpack at.key
    action <&&> continue = action >>= either (pure . Left . GitFailed) continue

-- | The directory name a repository's worktrees live under.
repositoryDirectory :: RepositoryId -> FilePath
repositoryDirectory identity = Text.unpack (Text.map (\c -> if isAlphaNum c then c else '-') (Text.dropWhile (== '-') (snd (Text.breakOnEnd "//" (repositoryIdText identity)))))

-- | Open (or reopen) the place a run works in a repository.
openRunWorktree :: FilePath -> AgentName -> WorkflowId -> LocalRepository -> IO (Either WorktreeError RunWorktree)
openRunWorktree stateDirectory agent runId repository = case repository.placement of
  SeparateWorktree -> openWorktreeAt WorktreeAt {stateDirectory, agent, key = suffix, repository = repository.identity, source = repository.source, base = repository.base, git = noGitOptions}
  InPlace -> openInPlace
  where
    suffix = Text.take 12 (Text.filter isHexDigit (Text.drop 7 (versionedDigest "shikigami.local-worktree/1" (unWorkflowId runId, repositoryIdText repository.identity))))

    openInPlace =
      inspectInPlace stateDirectory (Just runId) repository >>= \case
        Left problem -> pure (Left problem)
        Right HeldByRun {branch, base} -> pure (Right (inPlace branch base))
        Right ReadyToOpen {branch, base} ->
          acquireLock (lockPath stateDirectory (repositoryDirectory repository.identity)) runId base <&> \case
            Left holder -> Left (CheckoutLocked holder)
            Right () -> Right (inPlace branch base)

    inPlace branchName headCommit =
      RunWorktree {repository = repository.identity, source = repository.source, root = worktreeRoot repository.source, branch = branchName, base = headCommit, placement = InPlace, suffix}

-- | What an in-place run would find in a checkout, with the branch and the
-- commit it would start from.
data InPlaceState
  = -- | Clean, on a branch, and free.
    ReadyToOpen {branch :: !Text, base :: !Text}
  | -- | Already held by the asking run, which reopens it as it left it.
    HeldByRun {branch :: !Text, base :: !Text}
  deriving stock (Eq, Show)

-- | Whether an in-place run could open the repository's checkout now. It
-- changes nothing and takes no lock, so another run may still get there
-- first. Without a run id, every held checkout is another run's.
inspectInPlace :: FilePath -> Maybe WorkflowId -> LocalRepository -> IO (Either WorktreeError InPlaceState)
inspectInPlace stateDirectory asking repository =
  heldBy (lockPath stateDirectory (repositoryDirectory repository.identity)) >>= \case
    -- The run that holds the lock reopens without the clean-tree check: its
    -- own edits are what made the tree dirty. The lock records the base.
    Just (holder, base)
      | Just holder == (unWorkflowId <$> asking) ->
          either (Left . GitFailed) (\branch -> Right HeldByRun {branch, base}) <$> gitIn repository.source ["symbolic-ref", "--short", "HEAD"]
      | otherwise -> pure (Left (CheckoutLocked holder))
    Nothing -> do
      status <- gitIn repository.source ["status", "--porcelain"]
      current <- gitIn repository.source ["symbolic-ref", "--short", "HEAD"]
      commit <- gitIn repository.source ["rev-parse", "--verify", "HEAD^{commit}"]
      pure case (status, current, commit) of
        (Left detail, _, _) -> Left (GitFailed detail)
        (Right porcelain, _, _) | not (Text.null porcelain) -> Left CheckoutDirty
        (_, Left _, _) -> Left DetachedHead
        (_, _, Left detail) -> Left (BaseUnresolvable detail)
        (_, Right branch, Right base) -> Right ReadyToOpen {branch, base}

-- | Release an in-place run's lock. A separate worktree holds no lock.
releaseRunWorktree :: FilePath -> WorkflowId -> RunWorktree -> IO ()
releaseRunWorktree stateDirectory runId RunWorktree {placement, repository}
  | placement /= InPlace = pure ()
  | otherwise = do
      let path = lockPath stateDirectory (repositoryDirectory repository)
      heldBy path >>= \case
        Just (holder, _) | holder == unWorkflowId runId -> removeFile path
        _ -> pure ()

lockPath :: FilePath -> FilePath -> FilePath
lockPath stateDirectory name = stateDirectory </> "locks" </> (name <> ".lock")

-- | The run holding a lock and the base it recorded, when the lock exists.
heldBy :: FilePath -> IO (Maybe (Text, Text))
heldBy path = do
  exists <- fileExist path
  if not exists
    then pure Nothing
    else
      try @IOException (readFile path) <&> \case
        Right contents -> case Text.lines (Text.pack contents) of
          holder : heldBase : _ -> Just (Text.strip holder, Text.strip heldBase)
          [holder] -> Just (Text.strip holder, "")
          [] -> Just ("unknown", "")
        Left _ -> Just ("unknown", "")

-- | Create the lock exclusively, recording the run and its base commit.
acquireLock :: FilePath -> WorkflowId -> Text -> IO (Either Text ())
acquireLock path runId baseCommit = do
  createDirectoryIfMissing True (takeDirectory path)
  created <- try (openFd path WriteOnly defaultFileFlags {exclusive = True, creat = Just 0o600})
  case created of
    Right fd -> do
      closeFd fd
      withFile path WriteMode (`hPutStr` Text.unpack (unWorkflowId runId <> "\n" <> baseCommit <> "\n"))
      pure (Right ())
    Left (_ :: IOException) -> maybe (Left "unknown") (Left . fst) <$> heldBy path

-- | The @workspace.opened@ record entry: the repository, the placement, the
-- root, the branch and the base commit (the documented undo point).
worktreeOpenedEntry :: RunWorktree -> Either Text RecordEntry
worktreeOpenedEntry RunWorktree {repository, root, branch, base, placement} = do
  kind <- mkRecordKind "workspace.opened"
  first recordErrorText $
    mkRecordEntry
      kind
      ( object
          [ "repository" .= repositoryIdText repository,
            "placement" .= placement,
            "root" .= worktreeRootPath root,
            "branch" .= branch,
            "base" .= base
          ]
      )

-- | Run @git -C directory args@ and return trimmed standard output.
gitIn :: FilePath -> [Text] -> IO (Either Text Text)
gitIn = gitWith noGitOptions

-- | Run @git -C directory args@ and return standard output byte for byte, for
-- @-z@ output: 'gitIn' decodes and trims.
gitBytes :: FilePath -> [Text] -> IO (Either Text ByteString.ByteString)
gitBytes directory arguments = do
  result <- try $ withFile "/dev/null" WriteMode \discarded ->
    withCreateProcess (proc "git" ("-C" : directory : (Text.unpack <$> arguments))) {std_in = NoStream, std_out = CreatePipe, std_err = UseHandle discarded} \_ out _ process -> do
      bytes <- maybe (pure ByteString.empty) ByteString.hGetContents out
      (,bytes) <$> waitForProcess process
  pure case result of
    Left (problem :: IOException) -> Left (Text.pack (show problem))
    Right (ExitSuccess, bytes) -> Right bytes
    Right (ExitFailure code, _) -> Left ("git " <> Text.unwords (take 1 arguments) <> " exited " <> Text.pack (show code))

-- | Run @git -C directory options args@ and return trimmed standard output.
gitWith :: GitOptions -> FilePath -> [Text] -> IO (Either Text Text)
gitWith (GitOptions options) directory arguments = do
  result <- try (readProcessWithExitCode "git" ("-C" : directory : (Text.unpack <$> options <> arguments)) "")
  pure case result of
    Left (problem :: IOException) -> Left (Text.pack (show problem))
    Right (ExitSuccess, out, _) -> Right (Text.strip (Text.pack out))
    Right (_, _, err) -> Left (Text.strip (Text.pack err))
