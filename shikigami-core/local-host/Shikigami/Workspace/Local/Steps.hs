-- | The workspace steps the local-operator tools perform, without an
-- authority, an action record or model JSON, so the machine daemon
-- (plan 121) performs the same steps at an exact commit under its own
-- bounds.
--
-- Every step takes the worktree's root. A path is checked by 'checkedPath'
-- before it touches the disk, and Git output is read with a byte bound.
module Shikigami.Workspace.Local.Steps
  ( -- * Paths
    PathRefusal (..),
    renderPathRefusal,
    checkedPath,

    -- * Files
    readWorktreeFile,
    listWorktreeFiles,
    ReplaceResult (..),
    replaceWorktreeFile,

    -- * Git
    gitBounded,
    reachableFrom,
    StatusView (..),
    worktreeStatus,
    worktreeDiff,
    CommitRequest (..),
    CommitResult (..),
    CommitOutcome (..),
    commitWorktree,
    removeWorktree,
    instructionFilesAt,
  )
where

import Control.Concurrent.Async (concurrently)
import Control.Exception (IOException, bracket, try)
import Control.Monad (forM)
import Data.ByteString (ByteString)
import Data.ByteString qualified as ByteString
import Data.ByteString.Unsafe (unsafeUseAsCStringLen)
import Data.List (isSuffixOf, sort)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Unique (hashUnique, newUnique)
import Foreign.Ptr (castPtr, plusPtr)
import Numeric (showHex)
import Shikigami.Workspace.Instructions (validWorkspacePath)
import Shikigami.Workspace.Launch (worktreeRootPath)
import Shikigami.Workspace.Local.Worktree (GitOptions (..), RunWorktree (..), gitWith)
import System.Directory (createDirectoryIfMissing, doesDirectoryExist)
import System.Exit (ExitCode (..))
import System.FilePath (splitDirectories, takeDirectory, takeFileName, (</>))
import System.IO (Handle)
import System.Posix.Files (fileMode, fileSize, getSymbolicLinkStatus, isRegularFile, isSymbolicLink, rename, setFileMode)
import System.Posix.IO (OpenMode (..), closeFd, creat, defaultFileFlags, exclusive, fdWriteBuf, openFd)
import System.Posix.Process (getProcessID)
import System.Posix.Types (Fd, FileMode)
import System.Posix.Unistd (fileSynchronise)
import System.Process (CreateProcess (..), StdStream (..), createProcess, proc, waitForProcess)

-- Paths ------------------------------------------------------------------------------

data PathRefusal = PathInvalid | PathNamesGit | PathThroughLink
  deriving stock (Eq, Show)

renderPathRefusal :: PathRefusal -> Text
renderPathRefusal = \case
  PathInvalid -> "the path must be a relative workspace path"
  PathNamesGit -> "the path may not name .git"
  PathThroughLink -> "the path may not pass through a symbolic link"

-- | A relative workspace path with no @..@, no @.git@ component and no
-- symbolic link on the way to it, or at it.
checkedPath :: FilePath -> Text -> IO (Either PathRefusal FilePath)
checkedPath root raw
  | not (validWorkspacePath raw) = pure (Left PathInvalid)
  | ".git" `elem` Text.splitOn "/" raw = pure (Left PathNamesGit)
  | otherwise = do
      let path = Text.unpack raw
      linked <-
        or <$> forM (prefixes (splitDirectories path)) \prefix -> do
          status <- try (getSymbolicLinkStatus (root </> prefix))
          pure (either (\(_ :: IOException) -> False) isSymbolicLink status)
      pure (if linked then Left PathThroughLink else Right path)
  where
    prefixes parts = [foldr1 (</>) (take n parts) | n <- [1 .. length parts]]

-- Files ------------------------------------------------------------------------------

-- | The bytes of a regular file of at most @limit@ bytes, or why not.
readWorktreeFile :: FilePath -> Int -> FilePath -> IO (Either Text ByteString)
readWorktreeFile root limit path = do
  status <- try (getSymbolicLinkStatus (root </> path))
  case status of
    Left (_ :: IOException) -> pure (Left "the file does not exist or cannot be read")
    Right found
      | not (isRegularFile found) -> pure (Left "the path is not a regular file")
      | fromIntegral (fileSize found) > limit -> pure (Left "the file is larger than the read bound")
      | otherwise -> either (\(_ :: IOException) -> Left "the file cannot be read") Right <$> try (ByteString.readFile (root </> path))

-- | Tracked and untracked, not ignored, paths under the literal prefix,
-- until their names total @limit@ bytes; 'True' when some were left out.
listWorktreeFiles :: GitOptions -> FilePath -> Text -> Int -> IO (Either Text ([Text], Bool))
listWorktreeFiles options root prefix limit =
  gitBounded options root ["ls-files", "-z", "--cached", "--others", "--exclude-standard"] (8 * 1048576) >>= \case
    Left problem -> pure (Left problem)
    Right (_, True) -> pure (Left "the listing exceeds its bound")
    Right (bytes, False) -> do
      let names = filter (Text.isPrefixOf prefix) (dedupe (Text.Encoding.decodeUtf8Lenient <$> filter (not . ByteString.null) (ByteString.split 0 bytes)))
          kept = takeWithin limit names
      pure (Right (kept, length kept < length names))
  where
    dedupe = go Nothing
      where
        go _ [] = []
        go previous (name : rest)
          | Just name == previous = go previous rest
          | otherwise = name : go (Just name) rest
    takeWithin budget = \case
      name : rest
        | ByteString.length (Text.Encoding.encodeUtf8 name) + 1 <= budget -> name : takeWithin (budget - ByteString.length (Text.Encoding.encodeUtf8 name) - 1) rest
      _ -> []

data ReplaceResult
  = Replaced
  | -- | The file already held the wanted bytes; nothing was written.
    AlreadyApplied
  | -- | The current content's digest is not the expected one: the digest of
    -- what is there, or 'Nothing' for no file.
    ReplaceConflict !(Maybe Text)
  deriving stock (Eq, Show)

-- | Replace a file when its current digest is @expected@ ('Nothing' for no
-- file): write a temporary file, sync it, rename it over the target and
-- sync the directory. Equal bytes are applied without a write.
replaceWorktreeFile :: (ByteString -> Text) -> FilePath -> FilePath -> Maybe Text -> ByteString -> IO (Either Text ReplaceResult)
replaceWorktreeFile digest root path expected wanted = do
  let target = root </> path
  status <- try (getSymbolicLinkStatus target)
  current <- case status of
    Left (_ :: IOException) -> pure (Right Nothing)
    Right found
      | isRegularFile found -> either (\(_ :: IOException) -> Left "the file cannot be read") (Right . Just . (,fileMode found)) <$> try (ByteString.readFile target)
      | otherwise -> pure (Left "the path is not a regular file")
  case current of
    Left problem -> pure (Left problem)
    Right (Just (bytes, _)) | bytes == wanted -> pure (Right AlreadyApplied)
    Right held
      | (digest . fst <$> held) /= expected -> pure (Right (ReplaceConflict (digest . fst <$> held)))
      | otherwise -> do
          written <- try do
            createDirectoryIfMissing True (takeDirectory target)
            publish target (maybe 0o644 snd held) wanted
          pure (either (\(problem :: IOException) -> Left ("the file could not be written: " <> Text.pack (show problem))) (const (Right Replaced)) written)

publish :: FilePath -> FileMode -> ByteString -> IO ()
publish target mode bytes = do
  unique <- hashUnique <$> newUnique
  pid <- getProcessID
  let directory = takeDirectory target
      temporary = directory </> ("." <> takeFileName target <> ".shikigami-" <> show pid <> "-" <> showHex unique "")
  bracket (openFd temporary WriteOnly defaultFileFlags {creat = Just 0o600, exclusive = True}) closeFd \fd -> do
    writeAll fd bytes
    fileSynchronise fd
  setFileMode temporary mode
  rename temporary target
  bracket (openFd directory ReadOnly defaultFileFlags) closeFd fileSynchronise

writeAll :: Fd -> ByteString -> IO ()
writeAll fd bytes = unsafeUseAsCStringLen bytes \(pointer, size) -> go (castPtr pointer) size
  where
    go _ 0 = pure ()
    go pointer remaining = do
      written <- fromIntegral <$> fdWriteBuf fd pointer (fromIntegral remaining)
      go (pointer `plusPtr` written) (remaining - written)

-- Git --------------------------------------------------------------------------------

-- | @git -C directory options args@, keeping at most @limit@ bytes of
-- standard output; 'True' when more was written. Standard input is closed.
gitBounded :: GitOptions -> FilePath -> [Text] -> Int -> IO (Either Text (ByteString, Bool))
gitBounded (GitOptions options) directory arguments limit = do
  result <- try do
    created <- createProcess (proc "git" ("-C" : directory : (Text.unpack <$> options <> arguments))) {std_in = NoStream, std_out = CreatePipe, std_err = CreatePipe}
    case created of
      (_, Just out, Just err, process) -> do
        ((kept, more), errors) <- concurrently (boundedRead out) (ByteString.take 1024 <$> ByteString.hGetContents err)
        code <- waitForProcess process
        pure (code, kept, more, errors)
      _ -> ioError (userError "git's pipes were not created")
  pure case result of
    Left (problem :: IOException) -> Left (Text.pack (show problem))
    Right (ExitSuccess, kept, more, _) -> Right (kept, more)
    Right (_, _, _, errors) -> Left (Text.strip (Text.Encoding.decodeUtf8Lenient errors))
  where
    boundedRead :: Handle -> IO (ByteString, Bool)
    boundedRead handle = do
      kept <- ByteString.hGet handle (limit + 1)
      more <- drain handle False
      pure (ByteString.take limit kept, ByteString.length kept > limit || more)
    drain handle seen = do
      chunk <- ByteString.hGetSome handle 65536
      if ByteString.null chunk then pure seen else drain handle True

-- | Whether @commit@ is in @source@'s object store and is @selector@'s
-- commit or one of its ancestors.
reachableFrom :: GitOptions -> FilePath -> Text -> Text -> IO (Either Text Bool)
reachableFrom options source selector commit =
  gitWith options source ["cat-file", "-e", commit <> "^{commit}"] >>= \case
    Left _ -> pure (Right False)
    Right _ ->
      gitWith options source ["rev-parse", "--verify", selector <> "^{commit}"] >>= \case
        Left problem -> pure (Left problem)
        Right tip -> Right . either (const False) (const True) <$> gitWith options source ["merge-base", "--is-ancestor", commit, tip]

-- | @HEAD@ and the changed paths, tracked or not, renames by their new path.
data StatusView = StatusView {head :: !Text, changed :: ![Text]}
  deriving stock (Eq, Show)

worktreeStatus :: GitOptions -> FilePath -> IO (Either Text StatusView)
worktreeStatus options root =
  gitWith options root ["rev-parse", "--verify", "HEAD"] >>= \case
    Left problem -> pure (Left problem)
    Right head' ->
      gitBounded options root ["status", "--porcelain=v1", "-z", "--untracked-files=all"] (4 * 1048576) >>= \case
        Left problem -> pure (Left problem)
        Right (_, True) -> pure (Left "the status exceeds its bound")
        -- In path order: Git lists untracked paths after tracked ones, and a
        -- diff records new files as intended additions.
        Right (bytes, False) -> pure (Right StatusView {head = head', changed = sort (paths (Text.Encoding.decodeUtf8Lenient <$> filter (not . ByteString.null) (ByteString.split 0 bytes)))})
  where
    paths = \case
      entry : rest
        | Text.take 1 entry `elem` ["R", "C"] -> Text.drop 3 entry : paths (drop 1 rest)
        | otherwise -> Text.drop 3 entry : paths rest
      [] -> []

-- | The diff of the worktree against @HEAD@, at most @limit@ bytes; 'True'
-- when it was cut. No external diff program or text conversion runs.
-- | The worktree against @HEAD@, new files included: untracked paths that
-- are not ignored are first recorded as intended additions in the
-- worktree's own index, which a commit stages fully anyway.
worktreeDiff :: GitOptions -> FilePath -> Int -> IO (Either Text (ByteString, Bool))
worktreeDiff options root limit =
  gitWith options root ["add", "--all", "--intent-to-add"] >>= \case
    Left problem -> pure (Left problem)
    Right _ -> gitBounded options root ["diff", "--no-ext-diff", "--no-textconv", "HEAD"] limit

data CommitRequest = CommitRequest
  { expectedParent :: !Text,
    message :: !Text,
    -- | The @Shikigami-Operation@ trailer, which lets a new attempt converge
    -- on the commit an uncertain earlier one made.
    operation :: !Text,
    -- | Further trailers, in order.
    trailers :: ![(Text, Text)]
  }
  deriving stock (Eq, Show)

data CommitResult = CommitResult {commit :: !Text, parent :: !Text, tree :: !Text, paths :: ![Text]}
  deriving stock (Eq, Show)

data CommitOutcome
  = Committed !CommitResult
  | -- | @HEAD@ is not the expected parent, nor a commit of this operation on it.
    ParentMoved !Text
  | -- | Nothing changed since @HEAD@.
    NothingToCommit !Text
  deriving stock (Eq, Show)

-- | Commit every change on the expected parent, or find the commit an
-- earlier attempt of the same operation made. Hooks and signing follow the
-- options; the committer falls back to @Shikigami@ when the repository
-- names none.
commitWorktree :: GitOptions -> FilePath -> CommitRequest -> IO (Either Text CommitOutcome)
commitWorktree options root request =
  git ["rev-parse", "--verify", "HEAD"] >>= \case
    Left problem -> pure (Left problem)
    Right head'
      | head' == request.expectedParent ->
          worktreeStatus options root >>= \case
            Left problem -> pure (Left problem)
            Right status
              | null status.changed -> pure (Right (NothingToCommit head'))
              | otherwise -> do
                  identity <- either (const ["-c", "user.name=Shikigami", "-c", "user.email=shikigami@localhost"]) (const []) <$> git ["config", "user.email"]
                  added <- git ["add", "-A"]
                  committed <- gitWith (withOptions identity) root ["commit", "--no-verify", "--quiet", "-m", body]
                  case (added, committed) of
                    (Right _, Right _) -> git ["rev-parse", "--verify", "HEAD"] >>= either (pure . Left) (fmap (fmap Committed) . result head')
                    (Left problem, _) -> pure (Left problem)
                    (_, Left problem) -> pure (Left problem)
      | otherwise -> do
          parent <- git ["rev-parse", "--verify", "HEAD^"]
          message <- git ["log", "-1", "--format=%B", "HEAD"]
          case (parent, message) of
            (Right parent', Right text)
              | parent' == request.expectedParent && operationTrailer `elem` (Text.strip <$> Text.lines text) -> fmap Committed <$> result parent' head'
            _ -> pure (Right (ParentMoved head'))
  where
    git = gitWith options root
    withOptions extra = let GitOptions base = options in GitOptions (base <> extra)
    operationTrailer = "Shikigami-Operation: " <> request.operation
    body = Text.strip request.message <> "\n\n" <> Text.intercalate "\n" [key <> ": " <> value | (key, value) <- ("Shikigami-Operation", request.operation) : request.trailers]
    result parent commit = do
      tree <- git ["rev-parse", "--verify", commit <> "^{tree}"]
      changed <- gitBounded options root ["diff", "--name-only", "-z", "--no-renames", parent, commit] 1048576
      pure case (tree, changed) of
        (Right tree', Right (bytes, False)) -> Right CommitResult {commit, parent, tree = tree', paths = Text.Encoding.decodeUtf8Lenient <$> filter (not . ByteString.null) (ByteString.split 0 bytes)}
        (Left problem, _) -> Left problem
        (_, Left problem) -> Left problem
        (_, Right (_, True)) -> Left "the changed paths exceed their bound"

-- | Remove a separate worktree, keeping its branch. A worktree already gone
-- is pruned from the source's records.
removeWorktree :: GitOptions -> RunWorktree -> IO (Either Text ())
removeWorktree options worktree = do
  let root = worktreeRootPath worktree.root
  exists <- doesDirectoryExist root
  if exists
    then fmap (const ()) <$> gitWith options worktree.source ["worktree", "remove", "--force", Text.pack root]
    else fmap (const ()) <$> gitWith options worktree.source ["worktree", "prune"]

-- | The @AGENTS.md@ files at a commit, read from the object store.
instructionFilesAt :: GitOptions -> FilePath -> Text -> IO (Either Text [(Text, Text)])
instructionFilesAt options root commit =
  gitWith options root ["ls-tree", "-r", "--name-only", commit] >>= \case
    Left problem -> pure (Left problem)
    Right listed -> do
      let names = filter (\name -> name == "AGENTS.md" || "/AGENTS.md" `isSuffixOf` Text.unpack name) (Text.lines listed)
      shown <- forM names \name -> fmap (name,) <$> gitWith options root ["show", commit <> ":" <> name]
      pure (sequence shown)
