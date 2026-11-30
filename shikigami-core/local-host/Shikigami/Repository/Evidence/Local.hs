-- | Bounded access to an operator-maintained local Git object database.
module Shikigami.Repository.Evidence.Local (acquireLocalEvidence) where

import Control.Exception (IOException, try)
import Control.Monad (when)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Trans.Class (lift)
import Control.Monad.Trans.Except (ExceptT (..), runExceptT, throwE)
import Crypto.Hash.SHA256 qualified as SHA256
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as ASCII
import Data.Char (isControl)
import Data.Foldable (traverse_)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as UTF8
import Numeric (showHex)
import Shikigami.Repository
import Shikigami.Repository.Evidence
import System.Directory (canonicalizePath, doesDirectoryExist, doesFileExist, doesPathExist, pathIsSymbolicLink)
import System.Exit (ExitCode (..))
import System.FilePath (isAbsolute, (</>))
import System.IO.Error (isDoesNotExistError)
import System.Process
import System.Timeout (timeout)

-- | The executable is selected by trusted worker wiring. A worktree source
-- must own its .git directory. Bare sources must own their objects directory.
acquireLocalEvidence :: FilePath -> FilePath -> IO (Either EvidenceRefusal EvidenceProvider)
acquireLocalEvidence executable source
  | not (isAbsolute executable && isAbsolute source) = pure (Left SourceUnavailable)
  | otherwise = protect SourceUnavailable do
      root <- liftIO (canonicalizePath source)
      dotGit <- liftIO (doesDirectoryExist (root </> ".git"))
      let gitDir = if dotGit then root </> ".git" else root
      traverse_ checkDirectory [root, gitDir, gitDir </> "objects"]
      traverse_ (rejectRedirect . (gitDir </>)) ["commondir", "objects/info/alternates", "objects/info/http-alternates"]
      headExists <- liftIO (doesFileExist (gitDir </> "HEAD"))
      if headExists
        then
          pure
            EvidenceProvider
              { resolve = resolveCommit executable gitDir,
                readFile = readBlob executable gitDir
              }
        else throwE SourceUnavailable
  where
    rejectRedirect path = do
      exists <- liftIO (doesPathExist path)
      symlink <- liftIO (try @IOException (pathIsSymbolicLink path))
      when (exists || either (not . isDoesNotExistError) id symlink) (throwE SourceUnavailable)
    checkDirectory path = do
      directory <- liftIO (doesDirectoryExist path)
      if directory
        then do
          symlink <- liftIO (pathIsSymbolicLink path)
          if symlink then throwE SourceUnavailable else pure ()
        else throwE SourceUnavailable

resolveCommit :: FilePath -> FilePath -> EvidenceSelector -> IO (Either EvidenceRefusal Revision)
resolveCommit executable gitDir selector = protect SourceUnavailable do
  format <- git SourceUnavailable ["rev-parse", "--show-object-format"] 32
  if format == "sha1\n" then pure () else throwE UnsupportedObjectFormat
  revision <- case selector of
    FixedCommit fixed -> pure fixed
    Branch branch
      | validBranch branch -> do
          ref <- git SourceUnavailable ["for-each-ref", "--count=1", "--format=%(refname)%00%(objectname)%00%(symref)", Text.unpack branch] 1024
          case BS.split 0 ref of
            [name, oid, "\n"] | name == UTF8.encodeUtf8 branch -> parseObject SourceUnavailable (oid <> "\n")
            _ -> throwE SourceUnavailable
      | otherwise -> throwE SourceUnavailable
  objectType <- git SourceUnavailable ["cat-file", "-t", revisionArg revision] 16
  if objectType == "commit\n" then pure revision else throwE SourceUnavailable
  where
    git = successfulGit executable gitDir

readBlob :: FilePath -> FilePath -> RepoRef -> RelativePath -> Int -> Int -> IO (Either EvidenceRefusal EvidenceFile)
readBlob executable gitDir repository path fileLimit remaining = protect PinnedSourceUnavailable do
  tree <-
    git ["rev-parse", "--verify", revisionArg repository.revision <> "^{tree}"] 64
      >>= parseObject PinnedSourceUnavailable
  blob <- walk tree (Text.splitOn "/" (relativePathText path))
  blobType <- git ["cat-file", "-t", revisionArg blob] 16
  if blobType == "blob\n" then pure () else throwE PinnedSourceUnavailable
  sizeOutput <- git ["cat-file", "-s", revisionArg blob] 32
  size <- case ASCII.readInteger (ASCII.dropWhileEnd (== '\n') sizeOutput) of
    Just (value, rest) | value >= 0 && BS.null rest -> pure value
    _ -> throwE PinnedSourceUnavailable
  if size > toInteger fileLimit then throwE FileBytesExceeded else pure ()
  if size > toInteger remaining then throwE TotalBytesExceeded else pure ()
  raw <- git ["cat-file", "blob", revisionArg blob] (fromInteger size)
  if toInteger (BS.length raw) == size then pure () else throwE PinnedSourceUnavailable
  content <- either (const (throwE UnsupportedContent)) pure (UTF8.decodeUtf8' raw)
  if Text.any binaryControl content then throwE UnsupportedContent else pure ()
  pure EvidenceFile {content, bytes = BS.length raw, reference = ContentReference {repository, path, digest = sha256 raw}}
  where
    git = successfulGit executable gitDir PinnedSourceUnavailable
    walk _ [] = throwE InvalidPath
    walk tree (component : rest) = do
      entry <- git ["ls-tree", "-z", revisionArg tree, "--", Text.unpack component] 1024
      case ASCII.break (== '\t') entry of
        ("", "") -> throwE FileMissing
        (metadata, name)
          | name == "\t" <> UTF8.encodeUtf8 component <> "\0" ->
              case (ASCII.words metadata, rest) of
                (["120000", "blob", _], _) -> throwE SymlinkRefused
                (["040000", "tree", oid], _ : _) -> parseObject PinnedSourceUnavailable (oid <> "\n") >>= flip walk rest
                ([mode, "blob", oid], []) | mode `elem` ["100644", "100755"] -> parseObject PinnedSourceUnavailable (oid <> "\n")
                _ -> throwE UnsupportedContent
        _ -> throwE PinnedSourceUnavailable
    binaryControl character = isControl character && character `notElem` ("\t\n\r" :: String)

revisionArg :: Revision -> String
revisionArg = Text.unpack . revisionText

parseObject :: EvidenceRefusal -> BS.ByteString -> ExceptT EvidenceRefusal IO Revision
parseObject refusal output = case UTF8.decodeUtf8' output of
  Right line | Just oid <- Text.stripSuffix "\n" line -> either (const (throwE refusal)) pure (mkRevision oid)
  _ -> throwE refusal

sha256 :: BS.ByteString -> Text
sha256 = ("sha256:" <>) . Text.pack . concatMap hex . BS.unpack . SHA256.hash
  where
    hex byte = if byte < 16 then '0' : showHex byte "" else showHex byte ""

protect :: EvidenceRefusal -> ExceptT EvidenceRefusal IO a -> IO (Either EvidenceRefusal a)
protect refusal action =
  try @IOException (runExceptT action) >>= pure . either (const (Left refusal)) id

successfulGit :: FilePath -> FilePath -> EvidenceRefusal -> [String] -> Int -> ExceptT EvidenceRefusal IO BS.ByteString
successfulGit executable gitDir refusal args limit = do
  result <- lift (gitOutput executable gitDir args limit)
  case result of
    Right (ExitSuccess, output) -> pure output
    _ -> throwE refusal

gitOutput :: FilePath -> FilePath -> [String] -> Int -> IO (Either EvidenceRefusal (ExitCode, BS.ByteString))
gitOutput executable gitDir args limit = do
  result <- timeout (10 * 1000000) $
    withCreateProcess command \_ outputHandle _ handle -> case outputHandle of
      Nothing -> pure (Left SourceUnavailable)
      Just output -> do
        bytes <- BS.hGet output (limit + 1)
        if BS.length bytes > limit
          then pure (Left SourceUnavailable)
          else do
            status <- waitForProcess handle
            pure (Right (status, bytes))
  pure (maybe (Left SourceUnavailable) id result)
  where
    command =
      (proc executable (["--no-replace-objects", "--git-dir=" <> gitDir, "-c", "core.hooksPath=/dev/null"] <> args))
        { env =
            Just
              [ ("GIT_CONFIG_NOSYSTEM", "1"),
                ("GIT_CONFIG_GLOBAL", "/dev/null"),
                ("GIT_LITERAL_PATHSPECS", "1"),
                ("GIT_NO_LAZY_FETCH", "1"),
                ("GIT_OPTIONAL_LOCKS", "0"),
                ("GIT_ALLOW_PROTOCOL", ""),
                ("GIT_TERMINAL_PROMPT", "0"),
                ("LC_ALL", "C")
              ],
          cwd = Just gitDir,
          std_in = NoStream,
          std_out = CreatePipe,
          std_err = NoStream
        }
