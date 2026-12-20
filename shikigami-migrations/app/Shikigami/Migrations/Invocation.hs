-- | The name @shikigami-migrate@ shows in usage and messages.
--
-- Reached through the @shikigami@ front door, the migration command is @shikigami db@:
-- the front door sets @SHIKIGAMI_INVOKED_AS@ to the words typed before it
-- replaces itself with this executable. This copies the rule of
-- @Shikigami.App.Cli@ in @shikigami-core@ (@mkProgramName@,
-- @resolveProgramName@, @execParserAs@), because this package depends on no
-- sibling (docs/adr/0032; docs/plans/151, Decision Log).
module Shikigami.Migrations.Invocation
  ( invokedAsVariable,
    invokedProgramName,
    wellFormedProgramName,
    execParserNamed,
  )
where

import Data.Char (isAsciiLower, isDigit)
import Options.Applicative (ParserInfo, ParserPrefs, ParserResult (..), execCompletion, execParserPure, renderFailure)
import System.Environment (getProgName, lookupEnv, unsetEnv)
import System.Exit (ExitCode (..), exitSuccess, exitWith)
import System.IO (hPutStrLn, stderr)

-- | Set by the front door to the words typed up to the route.
invokedAsVariable :: String
invokedAsVariable = "SHIKIGAMI_INVOKED_AS"

-- | The name to show in usage and messages: the words in
-- 'invokedAsVariable' when they are well formed, else this process's own
-- name when it is, else the given default. Removes the variable from this
-- process's environment either way, so a process this one starts does not
-- inherit a name meant for this one.
invokedProgramName :: String -> IO String
invokedProgramName fallback = do
  invoked <- lookupEnv invokedAsVariable
  unsetEnv invokedAsVariable
  own <- getProgName
  pure case filter wellFormedProgramName (maybe [] pure invoked <> [own]) of
    name : _ -> name
    [] -> fallback

-- | One to four words of lower-case ASCII letters, digits and hyphens, one
-- space apart, at most 64 characters.
wellFormedProgramName :: String -> Bool
wellFormedProgramName candidate =
  not (null candidate) && length candidate <= 64 && length parts <= 4 && all validWord parts
  where
    parts = splitOnSpace candidate
    validWord part = not (null part) && all (\character -> isAsciiLower character || isDigit character || character == '-') part
    splitOnSpace text = case break (== ' ') text of
      (word, []) -> [word]
      (word, _ : rest) -> word : splitOnSpace rest

-- | 'Options.Applicative.execParser' under a given program name.
execParserNamed :: String -> ParserPrefs -> ParserInfo a -> [String] -> IO a
execParserNamed name preferences parser arguments =
  case execParserPure preferences parser arguments of
    Success value -> pure value
    Failure failure -> do
      let (message, exit) = renderFailure failure name
      case exit of
        ExitSuccess -> putStrLn message
        _ -> hPutStrLn stderr message
      exitWith exit
    CompletionInvoked completion -> do
      execCompletion completion name >>= putStr
      exitSuccess
