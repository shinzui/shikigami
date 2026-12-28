{-# LANGUAGE ViewPatterns #-}

-- | The local-operator coding-agent runner (EP-2 of MasterPlan 22).
--
-- A step runs a vendor coding tool through the mounted Baikai CLI
-- (@shikigami-agent-launch unattended agent run@) as a detached child in its
-- own session, with its JSON envelope and standard error redirected into a
-- per-attempt directory outside the worktree. That directory is the attempt's
-- recovery state: a restarted worker reads it, collects a finished result,
-- reattaches to a live launcher, or gives up as uncertain
-- ("Shikigami.Process.Attempt"). It never launches an attempt twice.
module Shikigami.CodingAgent.Local
  ( LocalCodingAgentConfig (..),
    localCodingAgentRunner,
    settleEnvelope,
    finalMessageOf,
    fullFinalMessage,
    finalMessageFile,
    safeName,
    commitSubject,
  )
where

import Control.Applicative ((<|>))
import Control.Exception (IOException, try)
import Control.Monad (forM, forM_, unless, void)
import Control.Monad.Trans.Except (ExceptT (..), runExceptT)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as ByteString
import Data.ByteString.Lazy qualified as LazyByteString
import Data.Char (isAlphaNum, isAsciiLower)
import Data.Maybe (fromMaybe, mapMaybe)
import Data.Scientific (toBoundedInteger)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Time (addUTCTime, diffUTCTime, getCurrentTime)
import Keiro.Workflow (unWorkflowId)
import Shikigami.Agent.DeclarationValue (declarationCoordinateText)
import Shikigami.Agent.Name (agentNameText)
import Shikigami.Authority (Action (LaunchCodingAgent), mkCodingAgentTarget)
import Shikigami.Capability.Declared (ToolDecl, cliTools, mcpRequests, renderCliToolDecl)
import Shikigami.Capability.Declared.Catalog (checkMcpRequests, defaultToolCatalogPath, loadToolCatalog, renderToolResolutionError, stdioMcpOnly)
import Shikigami.Capability.Declared.Gate (GatedTools (..), claudeHookSettings, claudeMcpConfig, codexMcpArguments)
import Shikigami.Capability.Mcp (McpToolRequest (..), mcpServerIdText, mcpToolNameText)
import Shikigami.CodingAgent.Types
import Shikigami.CodingAgent.Workflow (CodingAgentAdmission (..), CodingAgentRunner (..), CodingAgentStepInput (..), codingAgentStepWorkflowId)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Output.Local (boundedLocalText)
import Shikigami.Process.Attempt
import Shikigami.Process.Local
import Shikigami.Record (ActionRecord (..), RecordEvent (..), mkRecordEntry, mkRecordKind)
import Shikigami.Repository (repositoryIdText)
import Shikigami.Workflow.Identity (checkWorkflowId)
import Shikigami.Workflow.StepChild (StepChild (..), stepChildOf, stepChildRun)
import Shikigami.Workspace.Launch (worktreeRootPath)
import Shikigami.Workspace.Local.Adapters (LocalWorkspace (..))
import Shikigami.Workspace.Local.Worktree (RunWorktree (..), WorktreeError (BranchNameInvalid), gitBytes, gitIn, openRunWorktree, renderWorktreeError)
import System.Directory (createDirectoryIfMissing, doesFileExist, makeAbsolute, renameFile)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath (takeFileName, (</>))
import System.Posix.Files (setFileMode)
import System.Process

data LocalCodingAgentConfig = LocalCodingAgentConfig
  { -- | The @shikigami-agent-launch@ executable that mounts Baikai's CLI.
    launcher :: !FilePath,
    -- | The @shikigami-local@ executable whose @gate@ command Claude Code's
    -- PreToolUse hook runs for each shell and MCP call (EP-3 M3).
    gate :: !FilePath
  }

localCodingAgentRunner :: LocalCodingAgentConfig -> LocalWorkspace -> CodingAgentRunner
localCodingAgentRunner config local =
  CodingAgentRunner
    { admit = admitStep config local,
      attempt = attemptStep config local,
      settle = settleStep local
    }

-- | Decide the launch, open the run's worktree, fix the absolute deadline,
-- and prepare the attempt directory with copies of the attached skills.
admitStep :: LocalCodingAgentConfig -> LocalWorkspace -> CodingAgentStepInput -> IO (Either FailureReason CodingAgentAdmission)
admitStep config local input@CodingAgentStepInput {parent, step = requested, tools} =
  case mkCodingAgentTarget (providerText requested.provider) (accessText requested.access) (repositoryIdText local.repository.identity) of
    Left problem -> pure (Left (WorkspaceUnavailable problem))
    Right target ->
      local.authority.decide local.principal (LaunchCodingAgent target) >>= \case
        Left _ -> pure (Left (TierRefused ("the operator did not grant a " <> providerText requested.provider <> " coding agent on " <> repositoryIdText local.repository.identity)))
        Right _ ->
          either (pure . Left . BranchNameInvalid) (\run -> openRunWorktree local.stateDirectory local.agent run local.repository) (checkWorkflowId parent) >>= \case
            Left problem -> pure (Left (WorkspaceUnavailable (renderWorktreeError problem)))
            Right worktree -> do
              now <- getCurrentTime
              -- The step's own starting commit: an earlier step of the run
              -- may have committed on this worktree since it opened, and the
              -- step's change and "unchanged" are measured from here (FRIC-126).
              started <- headCommit (worktreeRootPath worktree.root)
              let child = unWorkflowId (codingAgentStepWorkflowId input)
                  directory = local.stateDirectory </> "attempts" </> Text.unpack (safeName child)
              createDirectoryIfMissing True directory
              copied <- copySkills directory requested.skills
              rendered <- renderTools config requested.provider (worktreeRootPath worktree.root) directory tools
              pure case (copied, rendered, started) of
                (_, _, Left problem) -> Left (WorkspaceUnavailable ("its starting commit cannot be read: " <> problem))
                (Left problem, _, _) -> Left (WorkspaceUnavailable problem)
                (_, Left problem, _) -> Left (Misconfigured problem)
                (Right skills, Right RenderedTools {claudeSettings, providerArgs, toolLines}, Right base) ->
                  Right
                    CodingAgentAdmission
                      { step = requested,
                        child,
                        repository = repositoryIdText worktree.repository,
                        root = worktreeRootPath worktree.root,
                        branch = worktree.branch,
                        base,
                        deadline = addUTCTime (fromIntegral (deadlineMinutesValue requested.deadlineMinutes * 60)) now,
                        attemptDirectory = directory,
                        skills,
                        claudeSettings,
                        providerArgs,
                        toolLines
                      }

-- | The declared tools as the vendor takes them.
data RenderedTools = RenderedTools
  { claudeSettings :: !(Maybe FilePath),
    providerArgs :: ![Text],
    toolLines :: ![Text]
  }

-- | Render the declared tools into the attempt directory and the vendor's
-- arguments. Claude Code: a PreToolUse hook running the gate over
-- @tools.json@ for every shell and MCP call, and an MCP configuration of only
-- the requested servers. Codex: the requested MCP servers with only their
-- requested tools enabled; Codex cannot confine shell commands, so declared
-- CLI tools are refused for it.
renderTools :: LocalCodingAgentConfig -> CodingAgentProvider -> FilePath -> FilePath -> [ToolDecl] -> IO (Either Text RenderedTools)
renderTools config provider root directory tools
  | null tools = pure (Right (RenderedTools Nothing [] []))
  | provider == Codex && not (null (cliTools tools)) = pure (Left "declared CLI tools cannot be confined for Codex; declare only MCP tools for a Codex step")
  | otherwise = do
      catalog <- loadToolCatalog =<< defaultToolCatalogPath
      case catalog >>= \loaded -> either (Left . renderToolResolutionError) Right (checkMcpRequests loaded (mcpRequests tools) >>= stdioMcpOnly "a coding agent") of
        Left problem -> pure (Left problem)
        Right servers -> do
          environment <- fmap (\(name, value) -> (Text.pack name, Text.pack value)) <$> getEnvironment
          let lines' = (renderCliToolDecl <$> cliTools tools) <> [mcpServerIdText request.server <> " (MCP): " <> Text.intercalate ", " (mcpToolNameText <$> foldr (:) [] request.tools) | request <- mcpRequests tools]
          case provider of
            Codex -> pure (Right (RenderedTools Nothing (codexMcpArguments root servers) lines'))
            ClaudeCode -> do
              let toolsFile = directory </> "tools.json"
                  settingsFile = directory </> "settings.json"
                  mcpFile = directory </> "mcp.json"
                  gateCommand = "'" <> Text.pack config.gate <> "' gate '" <> Text.pack toolsFile <> "'"
              LazyByteString.writeFile toolsFile (Aeson.encode GatedTools {cli = cliTools tools, mcp = mcpRequests tools})
              LazyByteString.writeFile settingsFile (Aeson.encode (claudeHookSettings gateCommand))
              LazyByteString.writeFile mcpFile (Aeson.encode (claudeMcpConfig root environment (fst <$> servers)))
              pure (Right (RenderedTools (Just settingsFile) ["--strict-mcp-config", "--mcp-config", Text.pack mcpFile] lines'))

-- | Copy each attached skill directory (it must hold a @SKILL.md@; at most
-- eight, 2 MiB in all) into the attempt directory, so the agent reads a copy
-- and never the original.
copySkills :: FilePath -> [SkillDirectory] -> IO (Either Text [(Text, FilePath)])
copySkills directory requested
  | length requested > 8 = pure (Left "a coding-agent step attaches at most eight skills")
  | otherwise = do
      copies <- forM requested \skill -> do
        source <- makeAbsolute (skillDirectoryPath skill)
        hasSkill <- doesFileExist (source </> "SKILL.md")
        if not hasSkill
          then pure (Left ("skill directory " <> Text.pack source <> " has no SKILL.md"))
          else do
            let name = Text.pack (takeFileName source)
                target = directory </> "skills" </> Text.unpack name
            createDirectoryIfMissing True (directory </> "skills")
            (code, _, err) <- readProcessWithExitCode "cp" ["-R", "-P", source <> "/.", target] ""
            pure if code == ExitSuccess then Right (name, target) else Left ("copying skill " <> name <> " failed: " <> Text.pack err)
      pure (sequence copies)

-- | The coding agent's own files in its attempt directory, beside the
-- generic ones of "Shikigami.Process.Local".
data AgentFiles = AgentFiles {evidence :: !FilePath, job :: !FilePath, prompt :: !FilePath}

agentFiles :: FilePath -> AgentFiles
agentFiles directory =
  AgentFiles
    { evidence = directory </> "evidence.json",
      job = directory </> "job.kdl",
      prompt = directory </> "prompt.md"
    }

-- | Launch or reattach, restart-safely.
attemptStep :: LocalCodingAgentConfig -> LocalWorkspace -> CodingAgentAdmission -> IO (AttemptResult Value)
attemptStep config local admission@CodingAgentAdmission {attemptDirectory, root, child} =
  runAttempt attemptDirectory admission.deadline parseEnvelope hooks launch
  where
    AgentFiles {evidence = evidenceFile, job = jobFile, prompt = promptFile} = agentFiles attemptDirectory
    hooks =
      AttemptHooks
        { launched = \LaunchRecord {pid} -> appendEntry local admission "coding-agent.launched" (object ["provider" .= providerText admission.step.provider, "access" .= accessText admission.step.access, "attempt" .= attemptDirectory, "pid" .= pid, "child" .= child]),
          reattached = \LaunchRecord {pid} -> appendEntry local admission "coding-agent.reattached" (object ["attempt" .= attemptDirectory, "pid" .= pid, "child" .= child])
        }
    launch = do
      now <- getCurrentTime
      let minutesLeft = max 1 (ceiling (diffUTCTime admission.deadline now / 60) :: Integer)
      prompt <- composedPrompt admission
      ByteString.writeFile jobFile (Text.Encoding.encodeUtf8 (jobKdl admission.step minutesLeft admission.providerArgs))
      ByteString.writeFile promptFile (Text.Encoding.encodeUtf8 prompt)
      pure
        AttemptCommand
          { program = config.launcher,
            arguments = ["unattended", "agent", "run", "shikigami-step", "--config", Text.pack jobFile, "--prompt-file", Text.pack promptFile, "--run-id", child, "--evidence-file", Text.pack evidenceFile, "--json"] <> maybe [] (\file -> ["--claude-settings", Text.pack file]) admission.claudeSettings,
            workingDirectory = root
          }

-- | A complete Baikai envelope is a JSON object with an @outcome@.
parseEnvelope :: ByteString.ByteString -> Maybe Value
parseEnvelope bytes = case Aeson.decodeStrict bytes of
  Just value@(Object fields) | KeyMap.member "outcome" fields -> Just value
  _ -> Nothing

jobKdl :: CodingAgentStep -> Integer -> [Text] -> Text
jobKdl requested minutes providerArgs =
  Text.unlines
    ( [ "jobs {",
        "  shikigami-step {",
        "    provider " <> quote (providerText requested.provider),
        "    working-dir \".\"",
        "    timeout " <> quote (Text.pack (show minutes) <> "m"),
        "    output \"capture\"",
        "    output-format \"json\"",
        -- Claude Code's JSON output is the whole event list, whose last event
        -- holds the final message; a long session exceeds a mebibyte (EP-7's
        -- MasterPlan step printed 1 MiB), so keep 32 MiB, within Baikai's
        -- default 64 MiB ceiling.
        "    output-limit 33554432"
      ]
        <> maybe [] (\m -> ["    model " <> quote (vendorModelIdText m)]) requested.model
        <> maybe [] (\e -> ["    effort " <> quote (effortText e)]) requested.effort
        <> [ "    safety {",
             "      capability " <> quote (accessText requested.access)
           ]
        <> ["      provider-args " <> Text.unwords (quote <$> providerArgs) | not (null providerArgs)]
        <> [ "    }",
             "  }",
             "}"
           ]
    )
  where
    quote value = "\"" <> Text.replace "\"" "\\\"" value <> "\""

-- | The declaration's prompt, a fixed preamble about the worktree, each
-- attached skill inlined, and the trigger payload quoted as evidence.
composedPrompt :: CodingAgentAdmission -> IO Text
composedPrompt CodingAgentAdmission {step = requested, root, branch, skills, toolLines} = do
  inlined <- forM skills \(name, copy) -> do
    content <- try (ByteString.readFile (copy </> "SKILL.md"))
    pure case content of
      Right bytes -> "### Skill " <> name <> " (" <> Text.pack copy <> ")\n\n" <> Text.Encoding.decodeUtf8Lenient (ByteString.take 32768 bytes) <> "\n"
      Left (_ :: IOException) -> ""
  pure
    ( codingAgentPromptText requested.prompt
        <> "\n\n---\n\nYou are working in the Git worktree "
        <> Text.pack root
        <> " on branch "
        <> branch
        <> ". Make your changes there. Do not push, do not create or switch branches, and do not commit: Shikigami commits your changes when you finish. End with a short summary of what you changed.\n"
        <> (if null toolLines then "" else "\nThe only shell commands you may run are these declared tools, one plain command per call (no pipes, redirection or variables); anything else is refused and recorded:\n" <> Text.unlines (("- " <>) <$> toolLines))
        <> if null skills then "" else "\nRead these attached skills before you start; they describe how to do this kind of task.\n\n" <> Text.concat inlined
    )

-- | Map the collected envelope or the uncertainty to the step's outcome,
-- committing a completed change on the run branch.
settleStep :: LocalWorkspace -> CodingAgentAdmission -> AttemptResult Value -> IO CodingAgentOutcome
settleStep local admission result = do
  outcome <- case result of
    GaveUp reason -> do
      uncommitted <- statusSummary admission.root
      launch <- readJson (attemptFiles admission.attemptDirectory).launch
      appendEntry local admission "coding-agent.uncertain" (object ["reason" .= reason, "child" .= admission.child, "pid" .= ((\LaunchRecord {pid} -> pid) <$> launch)])
      pure (Uncertain UncertainRun {reason, uncommitted, launcherPid = (\LaunchRecord {pid} -> pid) <$> launch})
    NotLaunched detail -> pure (Failed (Unstartable detail))
    Collected envelope -> do
      keepFinalMessage local admission envelope
      evidence <- evidenceSummary admission.attemptDirectory
      settleEnvelope local admission envelope evidence
  importGateDecisions local admission
  appendEntry local admission "coding-agent.settled" (object ["outcome" .= outcomeLabel outcome, "child" .= admission.child, "detail" .= settledDetail outcome])
  pure outcome
  where
    settledDetail = \case
      Completed CompletedRun {exit, result = commit, changes} -> object ["exit" .= exit, "commit" .= commit, "files" .= length changes.files]
      other -> object ["summary" .= Text.take 256 (renderOutcome other)]

-- | Exit 75 is a timeout; Baikai's own refusals are failures; anything else
-- the agent ran to an end is completed, and its change is committed.
settleEnvelope :: LocalWorkspace -> CodingAgentAdmission -> Value -> Maybe EvidenceSummary -> IO CodingAgentOutcome
settleEnvelope local admission envelope evidence = case (exitCode, outcomeText) of
  (Just 75, _) -> do
    uncommitted <- statusSummary admission.root
    pure (TimedOut PartialRun {limit = admission.step.deadlineMinutes, uncommitted, evidence})
  (Just code, Just outcome)
    | outcome /= "ran", code `elem` [64, 69, 77, 78] -> pure (Failed (failure code))
  (Just code, _) -> do
    (committed, unsettled) <- commitChanges local admission (finalMessageOf envelope)
    (changes, measured) <- changeSummary admission committed
    -- The first problem met explains the later ones.
    let changeEvidence = maybe VerifiedDelta (UnverifiedDelta . Text.take 512) (unsettled <|> measured)
    pure (Completed CompletedRun {exit = code, changes, result = committed, finalMessage = finalMessageOf envelope, evidence, changeEvidence = Just changeEvidence})
  (Nothing, _) -> pure (Failed (Misconfigured "the Baikai envelope carries no exit code"))
  where
    field name = case envelope of
      Object fields -> KeyMap.lookup (Key.fromText name) fields
      _ -> Nothing
    exitCode = case field "exitCode" of
      Just (Number n) -> toBoundedInteger n
      _ -> Nothing
    outcomeText = case field "outcome" of
      Just (String t) -> Just t
      _ -> Nothing
    message = case field "message" of
      Just (String t) -> Text.take 512 t
      _ -> ""
    failure = \case
      77 -> RefusedByCeiling message
      69 -> Unstartable message
      _ -> Misconfigured message

-- | Commit everything the agent changed, only when something changed. The
-- subject is the one the agent proposed in its final message (see
-- 'commitSubject'). The second component says why the commit named may not
-- hold everything the agent changed.
commitChanges :: LocalWorkspace -> CodingAgentAdmission -> Text -> IO (ResultCommit, Maybe Text)
commitChanges local admission finalMessage = do
  committing <- runExceptT do
    dirty <- ExceptT (explain "the worktree's status cannot be read" <$> worktreeStatus admission.root)
    unless (ByteString.null dirty) do
      _ <- ExceptT (explain "the changes could not be staged" <$> gitIn admission.root ["add", "-A"])
      let message = commitSubject (agentNameText local.agent) (stepOf admission.child) finalMessage <> "\n\nShikigami-Run: " <> parentOf admission.child <> "\nShikigami-Agent: " <> agentNameText local.agent
      void (ExceptT (explain "the changes could not be committed" <$> gitIn admission.root ["-c", "commit.gpgsign=false", "commit", "--no-verify", "--quiet", "-m", message]))
  -- The agent may have committed itself, so HEAD decides either way.
  ended <- explain "the final commit cannot be read" <$> headCommit admission.root
  pure
    ( case ended of
        Right commit | commit /= admission.base -> Committed commit
        _ -> Unchanged admission.base,
      either Just (const Nothing) (committing >> void ended)
    )
  where
    parentOf child = maybe child (.parent) (stepChildOf child)
    stepOf child = maybe "" (.key) (stepChildOf child)

-- | The commit subject for a coding agent's change. An agent may end its
-- answer with a line @Commit: <Conventional Commit subject>@ (the agent has
-- no @git commit@; the run commits for it). The last such line is used when
-- it is one line of at most 100 characters shaped @type(scope)!: summary@;
-- otherwise the subject names the agent and the step,
-- @chore(AGENT): STEP@.
commitSubject :: Text -> Text -> Text -> Text
commitSubject agent step finalMessage =
  case reverse [Text.strip rest | line <- Text.lines finalMessage, Just rest <- [Text.stripPrefix "Commit:" (Text.strip (Text.dropWhile (`elem` ("`*" :: String)) (Text.strip line)))]] of
    proposed : _
      | let subject = Text.dropAround (`elem` ("`* " :: String)) proposed,
        conventional subject,
        Text.length subject <= 100 ->
          subject
    _ -> "chore(" <> agent <> "): " <> (if Text.null step then "coding-agent step" else step)
  where
    conventional subject =
      let (kind, afterKind) = Text.span isAsciiLower subject
          afterScope = case Text.uncons afterKind of
            Just ('(', scoped) | (scope, closing) <- Text.breakOn ")" scoped, not (Text.null scope), not (Text.null closing) -> Text.drop 1 closing
            _ -> afterKind
          afterBang = maybe afterScope id (Text.stripPrefix "!" afterScope)
       in not (Text.null kind) && maybe False (not . Text.null . Text.strip) (Text.stripPrefix ": " afterBang)

-- | The step's whole committed change, from its first commit to its last, and
-- why that list may not be complete. A rename is a deletion and an addition,
-- so both of its paths are listed.
changeSummary :: CodingAgentAdmission -> ResultCommit -> IO (ChangeSummary, Maybe Text)
changeSummary admission result = do
  let commit = case result of
        Committed ended -> ended
        Unchanged base -> base
  listed <- gitBytes admission.root ["diff", "--no-ext-diff", "--ignore-submodules=none", "--no-renames", "--name-status", "-z", admission.base <> ".." <> commit, "--"]
  branch <- gitIn admission.root ["symbolic-ref", "--quiet", "--short", "HEAD"]
  left <- worktreeStatus admission.root
  let parsed = explain "the change cannot be listed" listed >>= parseNameStatus
      settled = do
        _ <- parsed
        _ <- if branch == Right admission.branch then Right () else Left ("the worktree is no longer on branch " <> admission.branch)
        remaining <- explain "the worktree's status cannot be read" left
        if ByteString.null remaining then Right () else Left "the worktree still holds uncommitted changes"
  pure (listedChanges (either (const []) id parsed), either Just (const Nothing) settled)

-- | Read @--no-renames --name-status -z@: a status and a path, each ended by NUL.
parseNameStatus :: ByteString.ByteString -> Either Text [ChangedFile]
parseNameStatus bytes
  | ByteString.null bytes = Right []
  | otherwise = case ByteString.unsnoc bytes of
      Just (records, 0) -> pairs (ByteString.split 0 records)
      _ -> malformed
  where
    malformed = Left "Git's list of changed files is malformed"
    pairs = \case
      [] -> Right []
      status : path : rest
        | not (ByteString.null path) -> do
            change <- maybe malformed Right (lookup status [("A", Added), ("M", Modified), ("D", Deleted), ("T", Modified)])
            name <- either (const (Left "a changed file's name is not UTF-8")) Right (Text.Encoding.decodeUtf8' path)
            (ChangedFile {path = name, change} :) <$> pairs rest
      _ -> malformed

-- | Every uncommitted path, whatever the repository's own settings hide.
worktreeStatus :: FilePath -> IO (Either Text ByteString.ByteString)
worktreeStatus root = gitBytes root ["status", "--porcelain", "-z", "--untracked-files=normal", "--ignore-submodules=none"]

headCommit :: FilePath -> IO (Either Text Text)
headCommit root = gitIn root ["rev-parse", "--verify", "HEAD^{commit}"]

explain :: Text -> Either Text a -> Either Text a
explain what = either (Left . ((what <> ": ") <>)) Right

statusSummary :: FilePath -> IO ChangeSummary
statusSummary root = do
  listed <- gitIn root ["status", "--porcelain"]
  pure (summaryOf (either (const []) (fmap porcelainToNameStatus . Text.lines) listed))
  where
    porcelainToNameStatus line =
      let (code, path) = Text.splitAt 3 line
       in Text.strip (Text.replace "?" "A" code) <> "\t" <> path

summaryOf :: [Text] -> ChangeSummary
summaryOf lines' =
  listedChanges (mapMaybe parse lines')
  where
    parse line = case Text.splitOn "\t" line of
      code : rest@(_ : _) -> Just ChangedFile {path = last rest, change = changeOf (Text.take 1 code)}
      _ -> Nothing
    changeOf = \case
      "A" -> Added
      "D" -> Deleted
      "R" -> Renamed
      _ -> Modified

-- | At most 200 files listed; the rest are counted.
listedChanges :: [ChangedFile] -> ChangeSummary
listedChanges changed = ChangeSummary {files = take 200 changed, omitted = fromIntegral (max 0 (length changed - 200))}

-- | The agent's answer in an attempt directory, up to 1 MiB, for the operator
-- to read. No step reads it: a workflow's input is the journaled message.
finalMessageFile :: FilePath
finalMessageFile = "final-message.md"

-- | Keep the whole answer beside the envelope. A failure to write it is
-- recorded and never fails the step: the envelope still holds the answer.
keepFinalMessage :: LocalWorkspace -> CodingAgentAdmission -> Value -> IO ()
keepFinalMessage local admission envelope = do
  let path = admission.attemptDirectory </> finalMessageFile
      staging = path <> ".tmp"
  written <- try do
    ByteString.writeFile staging (Text.Encoding.encodeUtf8 (boundedLocalText (fullFinalMessage envelope)))
    setFileMode staging 0o600
    renameFile staging path
  case written of
    Right () -> pure ()
    Left (problem :: IOException) ->
      appendEntry local admission "coding-agent.message-not-kept" (object ["child" .= admission.child, "reason" .= Text.take 256 (Text.pack (show problem))])

-- | What the journal keeps of the last message: its first 16,384 characters.
finalMessageOf :: Value -> Text
finalMessageOf = Text.take 16384 . fullFinalMessage

-- | The agent's last message, whole: Claude's JSON @result@, else the
-- captured text.
fullFinalMessage :: Value -> Text
fullFinalMessage envelope = case envelope of
  Object fields -> case KeyMap.lookup "stdout" fields of
    Just (String out) -> case Aeson.decodeStrict (Text.Encoding.encodeUtf8 out) of
      Just (Object vendor) | Just (String result) <- KeyMap.lookup "result" vendor -> result
      -- Claude Code's JSON output is the event list; its last event of type
      -- @result@ carries the final message.
      Just (Array events) | (result : _) <- reverse [r | Object event <- foldr (:) [] events, KeyMap.lookup "type" event == Just (String "result"), Just (String r) <- [KeyMap.lookup "result" event]] -> result
      -- Codex's @--json@ output is one event per line; the final message is
      -- the text of its last completed @agent_message@ item.
      _ | (message : _) <- reverse (mapMaybe codexMessage (Text.lines out)) -> message
      _ -> lastNonEmpty out
    _ -> ""
  _ -> ""
  where
    codexMessage line = case Aeson.decodeStrict (Text.Encoding.encodeUtf8 line) of
      Just (Object event)
        | KeyMap.lookup "type" event == Just (String "item.completed"),
          Just (Object item) <- KeyMap.lookup "item" event,
          KeyMap.lookup "type" item == Just (String "agent_message"),
          Just (String text) <- KeyMap.lookup "text" item ->
            Just text
      _ -> Nothing
    lastNonEmpty out = case reverse (filter (not . Text.null . Text.strip) (Text.lines out)) of
      line : _ -> line
      [] -> ""

evidenceSummary :: FilePath -> IO (Maybe EvidenceSummary)
evidenceSummary directory = do
  let evidenceFile = (agentFiles directory).evidence
  exists <- doesFileExist evidenceFile
  if not exists
    then pure Nothing
    else do
      bytes <- ByteString.readFile evidenceFile
      let text name = case Aeson.decodeStrict bytes of
            Just (Object fields) | Just (String value) <- KeyMap.lookup name fields -> Just value
            _ -> Nothing
      pure
        ( Just
            EvidenceSummary
              { file = evidenceFile,
                digest = versionedDigest "shikigami.coding-agent-evidence/1" (Text.Encoding.decodeUtf8Lenient bytes),
                strength = fromMaybe "unknown" (text "strength"),
                session = text "session_id",
                reportedModel = text "model"
              }
        )

-- | The gate's decisions, one JSON object per line, become @tool.called@
-- entries of the run.
importGateDecisions :: LocalWorkspace -> CodingAgentAdmission -> IO ()
importGateDecisions local admission = do
  let path = admission.attemptDirectory </> "tool-calls.jsonl"
  exists <- doesFileExist path
  if not exists
    then pure ()
    else do
      lines' <- ByteString.split 10 <$> ByteString.readFile path
      forM_ [value | line <- lines', Just value@(Object _) <- [Aeson.decodeStrict line]] \value ->
        appendEntry local admission "tool.called" value

appendEntry :: LocalWorkspace -> CodingAgentAdmission -> Text -> Value -> IO ()
appendEntry local admission kindText payload = do
  at <- getCurrentTime
  case mkRecordKind kindText of
    Right kind
      | Right entry <- mkRecordEntry kind payload ->
          void (local.record.append RecordEvent {at, run = stepChildRun admission.child, principal = declarationCoordinateText local.principal, tier = local.tier, agent = Just local.agent, entry})
    _ -> pure ()

readJson :: (Aeson.FromJSON a) => FilePath -> IO (Maybe a)
readJson path = do
  exists <- doesFileExist path
  if exists then Aeson.decodeStrict <$> ByteString.readFile path else pure Nothing

-- | An attempt directory's name for a child workflow id. Distinct ids can
-- share a name, so a reader must refuse an ambiguous one.
safeName :: Text -> Text
safeName = Text.map (\c -> if isAlphaNum c || c == '-' then c else '_')
