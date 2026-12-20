-- | What every Shikigami executable has in common: a name, a configuration
-- role, and a parser that resolves settings before it acts.
--
-- This lives in @shikigami-core@ rather than in one of the executable-owning
-- packages because more than one package now ships executables that must
-- resolve configuration identically. 'runRole' /is/ the configuration
-- resolution — parse, resolve, act, in that order — and duplicating it would
-- let two packages disagree about when @--check-config@ runs relative to the
-- action opening a database or joining a consumer group.
--
-- The type is deliberately thin. It carries no behavior: each package builds
-- its own 'RoleInfo' values from its own parsers, and 'Shikigami.App.Config'
-- owns the 'Role' vocabulary that decides which keys a given binary requires.
module Shikigami.App.Role
  ( RoleInfo (..),
    runRole,
    runRoleAs,
  )
where

import Options.Applicative (ParserInfo)
import Shikigami.App.Cli (ProgramName, binaryProgramName, execParserAs, helpPrefs, programNameString, resolveProgramName)
import Shikigami.App.Config (AppConfig, Role)
import Shikigami.App.Config.Load (ConfigOptions, runAppConfigWith)
import Shikigami.Pack.Setting (PackSetting)
import System.Environment (getArgs, withProgName)

-- | One executable: what it is installed as, which role it plays for the
-- purpose of required-key checking, and how its command line parses.
--
-- Every parser has the same result type, which is exactly why a dropped or
-- misrouted flag is invisible to the type checker. Each package therefore keeps
-- a list of its own 'RoleInfo' values so a test can drive every parser without
-- listing them a second time.
data RoleInfo = RoleInfo
  { binaryName :: !String,
    role :: !Role,
    -- | The settings of the flow packs this executable composes; empty for a
    -- stock role. They join the accepted configuration keys (docs/adr/0129).
    packSettings :: ![PackSetting],
    parserInfo :: !(ParserInfo (AppConfig -> IO (), ConfigOptions))
  }

-- | An executable's @main@: parse the command line, resolve configuration, then
-- act.
--
-- The ordering is what makes @--check-config@ honest: configuration is fully
-- resolved and the role's required keys are checked before the action opens a
-- database, joins a consumer group, or registers a processor.
--
-- Usage and errors are rendered under the name the front door passed in
-- @SHIKIGAMI_INVOKED_AS@, else the process's own name, else 'binaryName'
-- ("Shikigami.App.Cli").
runRole :: RoleInfo -> IO ()
runRole info = do
  name <- resolveProgramName (binaryProgramName info.binaryName)
  arguments <- getArgs
  runRoleAs name arguments info

-- | 'runRole' for a caller that already knows the name and the arguments: the
-- front door running a plane in its own process.
runRoleAs :: ProgramName -> [String] -> RoleInfo -> IO ()
runRoleAs name arguments info = do
  preferences <- helpPrefs mempty
  (action, options) <- execParserAs name preferences info.parserInfo arguments
  config <- runAppConfigWith info.packSettings info.role options
  -- The action's own messages read the name the person typed through
  -- 'getProgName', so @shikigami local@ and @shikigami-local@ each speak as
  -- themselves.
  withProgName (programNameString name) (action config)
