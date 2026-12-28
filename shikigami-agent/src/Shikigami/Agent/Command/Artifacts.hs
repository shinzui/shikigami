{-# LANGUAGE CApiFFI #-}

-- | The files a run's steps left behind, listed by step and copied out
-- (plan 154, M2).
--
-- The journal names every child of a run; the runners derive an attempt
-- directory from a child's id. A coding agent's whole answer is
-- @final-message.md@ there, and an attempt settled before that file existed
-- still holds it inside @envelope.json@. Nothing here is a workflow input.
--
-- A step key is untrusted file-name input: an export writes only plain names
-- into one opened directory, never through a link, and never over a file that
-- holds something else.
module Shikigami.Agent.Command.Artifacts
  ( RunArtifact (..),
    ArtifactKind (..),
    ArtifactScope (..),
    ArtifactSelection (..),
    runArtifacts,
    askScope,
    renderArtifact,
    artifactValue,

    -- * Copying out
    ExportedMessage (..),
    exportFileName,
    exportMessages,
  )
where

import Control.Exception (bracket, throwIO, try)
import Control.Monad (filterM, unless, void, when)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Bifunctor (first)
import Data.ByteString (ByteString)
import Data.ByteString qualified as ByteString
import Data.ByteString.Internal qualified as ByteString (createAndTrim)
import Data.ByteString.Unsafe qualified as ByteString (unsafeUseAsCStringLen)
import Data.Char (isAsciiLower, isAsciiUpper, isDigit)
import Data.List (sortOn)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Foreign.C (CInt (..), CString, Errno (..), eEXIST, eNOENT, getErrno, throwErrno, withCString)
import Foreign.Ptr (castPtr, plusPtr)
import GHC.IO.Exception (IOException (ioe_errno))
import Keiro.Workflow (WorkflowId, unWorkflowId)
import Shikigami.CodingAgent.Local (finalMessageFile, fullFinalMessage, safeName)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Output.Local (boundedLocalText)
import Shikigami.Workflow.StepChild (StepChild (..), StepChildKind (..), stepChildOf)
import System.Directory (createDirectoryIfMissing)
import System.FilePath (dropTrailingPathSeparator, takeFileName, (</>))
import System.Posix.Files (fileSize, getFdStatus, getSymbolicLinkStatus, isRegularFile)
import System.Posix.IO (OpenFileFlags (..), OpenMode (ReadOnly, WriteOnly), closeFd, defaultFileFlags, fdReadBuf, fdWriteBuf, openFd, openFdAt)
import System.Posix.Process (getProcessID)
import System.Posix.Types (Fd (..))

-- | One kept file of a run.
data RunArtifact = RunArtifact
  { -- | The step's path in the bundle, for example @repos.2.bootstrap@.
    step :: !Text,
    kind :: !ArtifactKind,
    path :: !FilePath,
    bytes :: !Integer
  }
  deriving stock (Eq, Show)

data ArtifactKind = FinalMessage | ToolOutput
  deriving stock (Eq, Ord, Show)

-- | Every step, or only the steps whose key begins with an item's prefix,
-- which ends with a dot so that @repos.2.@ never matches @repos.20.@.
data ArtifactScope = WholeRun | ItemPrefix !Text
  deriving stock (Eq, Show)

data ArtifactSelection = MessagesOnly | IncludeToolLogs
  deriving stock (Eq, Show)

maxArtifacts :: Int
maxArtifacts = 2000

-- | The artifacts of one run in a state directory, given the run's
-- generation-zero step index, sorted by step and kind. More than 2,000, or an
-- attempt directory two steps share, is an error and never a partial list.
runArtifacts :: FilePath -> Map Text Value -> WorkflowId -> ArtifactScope -> ArtifactSelection -> IO (Either Text [RunArtifact])
runArtifacts stateDirectory journal run scope selection = case ambiguous of
  (one, two) : _ -> pure (Left ("the steps " <> one <> " and " <> two <> " share one attempt directory; their files cannot be told apart"))
  [] -> do
    found <- concat <$> traverse filesOf selected
    pure
      if length found > maxArtifacts
        then Left ("the run has " <> Text.pack (show (length found)) <> " artifacts, more than the " <> Text.pack (show maxArtifacts) <> " one listing holds; read them under " <> Text.pack (stateDirectory </> "attempts"))
        else Right (sortOn (\artifact -> (artifact.step, artifact.kind, artifact.path)) found)
  where
    children =
      [ (kind, key, child)
      | entry <- Map.keys journal,
        Just child <- [Text.stripPrefix "child:" entry],
        not (isResult entry),
        Just StepChild {kind = step, parent, generation = 0, key} <- [stepChildOf child],
        parent == unWorkflowId run,
        let kind = case step of CodingAgentChild -> FinalMessage; DeclaredToolChild -> ToolOutput
      ]
    -- A child's result is journaled under its own entry plus @:result@.
    isResult entry = maybe False (`Map.member` journal) (Text.stripSuffix ":result" entry)
    selected = [child | child@(kind, key, _) <- children, inScope key, kind == FinalMessage || selection == IncludeToolLogs]
    inScope key = case scope of
      WholeRun -> True
      ItemPrefix prefix -> prefix `Text.isPrefixOf` key
    owners = Map.fromListWith (<>) [(safeName child, [key]) | (_, key, child) <- children]
    ambiguous = [(one, two) | (_, _, child) <- selected, Just (one : two : _) <- [Map.lookup (safeName child) owners]]
    filesOf (kind, step, child) = do
      let directory = stateDirectory </> "attempts" </> Text.unpack (safeName child)
      case kind of
        ToolOutput -> catMaybes <$> traverse (regular step kind . (directory </>)) ["stdout.log", "stderr-tool.log"]
        FinalMessage ->
          -- An attempt older than the kept answer has only the envelope.
          maybe [] pure . listToMaybe . catMaybes <$> traverse (regular step kind . (directory </>)) [finalMessageFile, "envelope.json"]
    regular step kind path =
      try (getSymbolicLinkStatus path) >>= \case
        Right status | isRegularFile status -> pure (Just RunArtifact {step, kind, path, bytes = fromIntegral (fileSize status)})
        Right _ -> pure Nothing
        Left (_ :: IOException) -> pure Nothing

-- | The steps an ask is about, from its context: those of the innermost
-- @ForEach@ item that holds the asking step, or the whole run.
askScope :: Value -> ArtifactScope
askScope = \case
  Object fields
    | Just (String step) <- KeyMap.lookup "step" fields,
      enclosing@(_ : _) <- dropWhile (not . isIndex) (drop 1 (reverse (Text.splitOn "." step))) ->
        ItemPrefix (Text.intercalate "." (reverse enclosing) <> ".")
  _ -> WholeRun
  where
    isIndex part = not (Text.null part) && Text.all isDigit part

renderArtifact :: RunArtifact -> Text
renderArtifact artifact =
  artifact.step <> "  " <> kindText artifact <> "  " <> Text.pack (show artifact.bytes) <> " retained bytes  " <> completeness artifact <> "  " <> Text.pack artifact.path

artifactValue :: RunArtifact -> Value
artifactValue artifact = object ["step" .= artifact.step, "kind" .= kindText artifact, "bytes" .= artifact.bytes, "completeness" .= completeness artifact, "path" .= artifact.path]

-- A file listing knows retained size only. The gate owns capture loss.
completeness :: RunArtifact -> Text
completeness artifact = case artifact.kind of
  ToolOutput -> "capture unknown"
  FinalMessage -> "retained message"

kindText :: RunArtifact -> Text
kindText artifact = case (artifact.kind, takeFileName artifact.path) of
  (FinalMessage, "envelope.json") -> "final message (in its envelope)"
  (FinalMessage, _) -> "final message"
  (ToolOutput, "stdout.log") -> "tool stdout"
  (ToolOutput, _) -> "tool stderr"

-- | One answer in the destination, and whether this export wrote it.
data ExportedMessage = ExportedMessage
  { step :: !Text,
    path :: !FilePath,
    written :: !Bool
  }
  deriving stock (Eq, Show)

-- | The file name of a step's answer. A key of plain dotted components, at
-- most 180 bytes, is its own name; every other key is named by a digest.
exportFileName :: Text -> FilePath
exportFileName key
  | Text.length key <= 180 && all plain (Text.splitOn "." key) = Text.unpack key <> ".md"
  | otherwise = "~" <> Text.unpack (Text.takeWhileEnd (/= ':') (versionedDigest "shikigami.artifact-name/1" key)) <> ".md"
  where
    plain part = not (Text.null part) && Text.all (\c -> isAsciiLower c || isAsciiUpper c || isDigit c || c == '_' || c == '-') part

-- | Copy the coding agents' answers into a directory, one private Markdown
-- file per step. A file that already holds the same bytes is left alone; one
-- that holds anything else refuses the export before any file is written.
exportMessages :: FilePath -> [RunArtifact] -> IO (Either Text [ExportedMessage])
exportMessages destination artifacts = case clashes of
  (one, two) : _ -> pure (Left ("the steps " <> one <> " and " <> two <> " would share one file name in " <> Text.pack destination))
  [] ->
    first problemText <$> try do
      contents <- traverse (\artifact -> (artifact,) <$> messageOf artifact) messages
      createDirectoryIfMissing True destination
      bracket (openFd (dropTrailingPathSeparator destination) ReadOnly defaultFileFlags {nofollow = True, directory = True, cloexec = True}) closeFd \directory -> do
        absent <- filterM (\(artifact, content) -> not <$> holds directory (nameOf artifact) content) contents
        traverse
          ( \(artifact, content) -> do
              let new = any ((== nameOf artifact) . nameOf . fst) absent
              when new (publish directory (nameOf artifact) content)
              pure ExportedMessage {step = artifact.step, path = destination </> nameOf artifact, written = new}
          )
          contents
  where
    messages = filter (\artifact -> artifact.kind == FinalMessage) artifacts
    nameOf :: RunArtifact -> FilePath
    nameOf artifact = exportFileName artifact.step
    -- A case-insensitive file system gives two such names one file.
    clashes = [(one, two) | one : two : _ <- Map.elems (Map.fromListWith (<>) [(Text.toCaseFold (Text.pack (nameOf artifact)), [artifact.step]) | artifact <- messages])]
    problemText (problem :: IOException) = "cannot export to " <> Text.pack destination <> ": " <> Text.pack (show problem)

-- | An answer's bytes: the kept file, or the bounded message of its envelope.
messageOf :: RunArtifact -> IO ByteString
messageOf artifact = do
  -- The listing saw a regular file; a link put there since is refused.
  bytes <- bracket (openFd artifact.path ReadOnly defaultFileFlags {nofollow = True, nonBlock = True, cloexec = True}) closeFd readRegular
  if takeFileName artifact.path /= "envelope.json"
    then pure bytes
    else case Aeson.decodeStrict bytes of
      Just envelope -> pure (Text.Encoding.encodeUtf8 (boundedLocalText (fullFinalMessage envelope)))
      Nothing -> throwIO (userError (artifact.path <> " is not a readable envelope"))

readRegular :: Fd -> IO ByteString
readRegular fd = do
  status <- getFdStatus fd
  unless (isRegularFile status) (throwIO (userError "not a regular file"))
  ByteString.concat <$> chunks
  where
    chunks = do
      chunk <- ByteString.createAndTrim 1048576 \buffer -> fromIntegral <$> fdReadBuf fd buffer 1048576
      if ByteString.null chunk then pure [] else (chunk :) <$> chunks

-- | Whether the directory already holds exactly this content under a name.
-- Another kind of entry, or other content, is an error.
holds :: Fd -> FilePath -> ByteString -> IO Bool
holds directory name content =
  try (openFdAt (Just directory) name ReadOnly defaultFileFlags {nofollow = True, nonBlock = True, cloexec = True}) >>= \case
    Left problem
      | (Errno <$> ioe_errno problem) == Just eNOENT -> pure False
      | otherwise -> throwIO (userError (name <> " is not a regular file that can be compared"))
    Right fd -> do
      same <- bracket (pure fd) closeFd \opened -> do
        status <- getFdStatus opened
        if isRegularFile status && fileSize status == fromIntegral (ByteString.length content) then (== content) <$> readRegular opened else pure False
      unless same (throwIO (userError (name <> " already exists with different content")))
      pure True

-- | Write a private staging file and link it to its name, which fails rather
-- than replace an entry that appeared in the meantime.
publish :: Fd -> FilePath -> ByteString -> IO ()
publish directory name content = do
  process <- getProcessID
  let staging = "." <> show process <> "." <> name <> ".tmp"
  bracket (openFdAt (Just directory) staging WriteOnly defaultFileFlags {exclusive = True, creat = Just 0o600, nofollow = True, cloexec = True}) closeFd (`writeAll` content)
  linked <- withCString staging \from -> withCString name \to -> c_linkat (fdInt directory) from (fdInt directory) to 0
  problem <- getErrno
  removeAt directory staging
  when (linked /= 0) do
    if problem == eEXIST then void (holds directory name content) else throwIO (userError ("cannot create " <> name))

writeAll :: Fd -> ByteString -> IO ()
writeAll fd content = ByteString.unsafeUseAsCStringLen content \(start, total) ->
  let go offset = when (offset < total) do
        sent <- fdWriteBuf fd (castPtr start `plusPtr` offset) (fromIntegral (total - offset))
        go (offset + fromIntegral sent)
   in go 0

removeAt :: Fd -> FilePath -> IO ()
removeAt directory name = do
  removed <- withCString name \entry -> c_unlinkat (fdInt directory) entry 0
  when (removed /= 0) do
    problem <- getErrno
    unless (problem == eNOENT) (throwErrno ("remove " <> name))

fdInt :: Fd -> CInt
fdInt (Fd raw) = raw

foreign import capi "unistd.h linkat" c_linkat :: CInt -> CString -> CInt -> CString -> CInt -> IO CInt

foreign import capi "unistd.h unlinkat" c_unlinkat :: CInt -> CString -> CInt -> IO CInt
