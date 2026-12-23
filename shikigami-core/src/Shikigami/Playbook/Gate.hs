-- | What a playbook's @Gate@ step decides, as a pure function of the results
-- its run already journaled (plan 154, M5).
--
-- A check passes only when it is shown to hold: a missing result, one of the
-- wrong kind, an output that was cut and a change list that is not complete
-- all fail it. The meaning of an expectation never changes once shipped,
-- since a replay evaluates it again; a different meaning is a new alternative.
module Shikigami.Playbook.Gate
  ( StepFacts (..),
    OutputCut (..),
    CheckVerdict (..),
    CheckResult (..),
    GateVerdict (..),
    evaluateCheck,
    evaluateGate,
    renderGateVerdict,
    gateContext,
    checkValue,
    tally,
  )
where

import Data.Aeson (Value, object, (.=))
import Data.Char (isControl)
import Data.List (partition)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import Shikigami.Playbook (Ask (..), Check (..), Expectation (..))

-- | What a gate can read of one finished step.
data StepFacts
  = ToolFacts
      { exit :: !Int,
        stdout :: !Text,
        stderr :: !Text,
        -- | Whether either stream was cut at its limit.
        cut :: !OutputCut
      }
  | -- | Every path a coding agent's step changed, and how many were not listed.
    ChangeFacts {paths :: ![Text], omitted :: !Natural}
  | -- | The step finished, but what it did could not be established.
    UnavailableFacts !Text
  deriving stock (Eq, Show)

data OutputCut = Complete | Cut
  deriving stock (Eq, Show)

data CheckVerdict
  = CheckPassed
  | -- | Why it did not pass, at most 512 characters.
    CheckFailed !Text
  deriving stock (Eq, Show)

data CheckResult = CheckResult {label :: !Text, step :: !Text, verdict :: !CheckVerdict}
  deriving stock (Eq, Show)

data GateVerdict
  = -- | Every check passed and the gate asks only on failure.
    GateContinues !(NonEmpty CheckResult)
  | -- | A check failed, or the gate always asks.
    GateAsks ![CheckResult]
  deriving stock (Eq, Show)

-- | Decide one check over the facts of the steps it names.
evaluateCheck :: (Text -> Maybe StepFacts) -> Check -> CheckResult
evaluateCheck factsOf Check {label, step, expect} =
  CheckResult {label, step, verdict = either (CheckFailed . bounded 512) (const CheckPassed) decided}
  where
    decided = case expect of
      ExitZero -> () <$ succeeded step
      StdoutEmpty -> do
        (stdout, _) <- succeeded step
        none "the output is not empty" (nonblank stdout)
      OutputLacks needles -> do
        (stdout, stderr) <- succeeded step
        none "the output contains" [needle | needle <- needles, needle `Text.isInfixOf` stdout || needle `Text.isInfixOf` stderr]
      NoNewLines {baseline, marker} -> do
        (stdout, stderr) <- succeeded step
        (stdoutBefore, stderrBefore) <- succeeded baseline
        let known = Set.fromList (nonblank stdoutBefore <> nonblank stderrBefore)
            marked = filter (not . Text.null) . fmap Text.strip . filter (marker `Text.isInfixOf`) . Text.lines
        none ("not in " <> baseline) (filter (`Set.notMember` known) (marked stdout <> marked stderr))
      ChangesWithin allowed -> case factsOf step of
        Just ChangeFacts {paths, omitted}
          | omitted > 0 -> Left ("the change list is incomplete: " <> count omitted <> " more files changed")
          | otherwise -> none "changed outside the allowed paths" (filter (\path -> not (any (`admits` path) allowed)) paths)
        other -> Left (unreadable step "a coding agent's changes" other)
    succeeded name = case factsOf name of
      Just ToolFacts {exit, stdout, stderr, cut}
        | cut == Cut -> Left (about name <> "the output was cut or not valid text, so it cannot be checked")
        | exit /= 0 -> Left (about name <> "the command exited " <> count exit)
        | otherwise -> Right (stdout, stderr)
      other -> Left (unreadable name "a tool's result" other)
    -- The check's own step is named beside the reason already.
    about name = if name == step then "" else name <> ": "
    unreadable name wanted = \case
      Just (UnavailableFacts reason) -> about name <> reason
      Just _ -> name <> " left no " <> Text.drop 2 wanted <> " to read"
      Nothing -> name <> " left no result"
    nonblank = filter (not . Text.null) . fmap Text.strip . Text.lines
    none reason = \case
      [] -> Right ()
      offending ->
        let more = length offending - 5
         in Left (reason <> ": " <> Text.intercalate "; " (quoted <$> take 5 offending) <> (if more > 0 then "; and " <> count more <> " more" else ""))
    quoted value = "\"" <> bounded 80 value <> "\""

-- | Whether an allowed path covers a changed one: a directory ends with @/@
-- and covers its descendants, anything else is one exact file.
admits :: Text -> Text -> Bool
admits allowed path
  | "/" `Text.isSuffixOf` allowed = allowed `Text.isPrefixOf` path && allowed /= path
  | otherwise = allowed == path

evaluateGate :: Ask -> (Text -> Maybe StepFacts) -> [Check] -> GateVerdict
evaluateGate ask factsOf checks = case (ask, evaluateCheck factsOf <$> checks) of
  (OnFailure, first : rest) | all passed (first : rest) -> GateContinues (first :| rest)
  (_, results) -> GateAsks results

passed :: CheckResult -> Bool
passed result = result.verdict == CheckPassed

-- | @3 of 3 checks passed@ or @1 of 6 checks failed@.
tally :: [CheckResult] -> Text
tally results = case length (filter (not . passed) results) of
  0 | null results -> "no checks"
  0 -> count (length results) <> " of " <> checks <> " passed"
  failures -> count failures <> " of " <> checks <> " failed"
  where
    checks = count (length results) <> (if length results == 1 then " check" else " checks")

-- | The verdict lines an ask begins with, failed checks first.
renderGateVerdict :: Text -> [CheckResult] -> Text
renderGateVerdict key results =
  Text.unlines (("Gate " <> key <> ": " <> tally results <> ".") : (line <$> failures <> passes))
  where
    (passes, failures) = partition passed results
    line CheckResult {label, step, verdict} = case verdict of
      CheckPassed -> "passed  " <> label <> " (" <> step <> ")"
      CheckFailed reason -> "FAILED  " <> label <> " (" <> step <> "): " <> reason

-- | The @gate@ object of an ask's context.
gateContext :: Ask -> [CheckResult] -> Value
gateContext ask results =
  object
    [ "asks" .= (case ask of OnFailure -> "on failure"; Always -> "always" :: Text),
      "summary" .= tally results,
      "checks" .= (checkValue <$> results)
    ]

-- | One check's verdict, as an ask and the run's result carry it.
checkValue :: CheckResult -> Value
checkValue CheckResult {label, step, verdict} =
  object
    ( ["label" .= label, "step" .= step, "passed" .= (verdict == CheckPassed)]
        <> case verdict of
          CheckPassed -> []
          CheckFailed reason -> ["reason" .= reason]
    )

-- | One line of at most the given length: control characters become spaces.
bounded :: Int -> Text -> Text
bounded limit value =
  let shown = Text.map (\c -> if isControl c then ' ' else c) value
   in if Text.length shown > limit then Text.take (limit - 1) shown <> "…" else shown

count :: (Show a) => a -> Text
count = Text.pack . show
