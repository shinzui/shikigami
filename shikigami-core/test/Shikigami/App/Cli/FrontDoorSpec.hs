-- | Every rule of the front door's routing order, on a small table
-- ("Shikigami.App.Cli.FrontDoor").
module Shikigami.App.Cli.FrontDoorSpec (tests) where

import Data.Either (isLeft)
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.App.Cli
import Shikigami.App.Cli.FrontDoor
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "FrontDoor"
    [ testCase "rule 1: no arguments is refused" $
        expect ["refuse"] (resolve door []),
      testCase "rule 2: help and version at the root" do
        expect ["help"] (resolve door ["--help"])
        expect ["help"] (resolve door ["-h", "local"])
        expect ["front-door-version"] (resolve door ["--version"]),
      testCase "rule 3: a native leaf gets the extended name and the rest" $
        expect ["native", "shikigami local", "run", "x"] (resolve door ["local", "run", "x"]),
      testCase "rule 3: an external leaf gets the extended name and the rest" $
        expect ["external", "shikigami admin", "fake-admin", "runs", "show"] (resolve door ["admin", "runs", "show"]),
      testCase "rule 3: a group selects its child, and shows its help when none is given" do
        expect ["external", "shikigami agent run", "fake-agent-run", "--agent", "x"] (resolve door ["agent", "run", "--agent", "x"])
        expect ["help", "agent"] (resolve door ["agent"])
        expect ["help", "agent"] (resolve door ["agent", "--help"])
        expect ["help", "agent"] (resolve door ["agent", "-h", "run"]),
      testCase "rule 3: an unknown child of a group is refused with its close siblings" $
        case resolve door ["agent", "rn"] of
          Refuse (UnknownCommand path typed suggestions) -> do
            map commandWordText path @?= ["agent"]
            typed @?= "rn"
            map commandWordText suggestions @?= ["run"]
          other -> assertFailure (describe other),
      testCase "rule 4: version reports every part, in JSON on request" do
        expect ["versions", "text"] (resolve door ["version"])
        expect ["versions", "json"] (resolve door ["version", "--json"])
        expect ["refuse"] (resolve door ["version", "--yaml"]),
      testCase "rule 5: a legacy verb keeps the root name and every argument" $
        expect ["external", "shikigami", "fake-admin", "validate", "x"] (resolve door ["validate", "x"]),
      testCase "rule 5: a native legacy target runs in process" $
        expect ["native", "shikigami", "validate", "x"] (resolve nativeDoor ["validate", "x"]),
      testCase "rule 6: an option the front door does not own is legacy" do
        expect ["external", "shikigami", "fake-admin", "--config", "x", "validate"] (resolve door ["--config", "x", "validate"])
        expect ["external", "shikigami", "fake-admin", "--json", "wf", "list"] (resolve door ["--json", "wf", "list"]),
      testCase "rule 6: without a legacy table an option is refused" $
        expect ["refuse"] (resolve bareDoor ["--json"]),
      testCase "rule 7: a near miss is refused with the plane suggested" do
        case resolve door ["lcoal", "run"] of
          Refuse refusal@(UnknownCommand [] "lcoal" suggestions) -> do
            map commandWordText suggestions @?= ["local"]
            renderRefusal door refusal @?= "shikigami: unknown command 'lcoal'. Did you mean 'local'?\nRun 'shikigami --help' for the commands.\n"
          other -> assertFailure (describe other)
        case resolve door ["zzzzzz"] of
          Refuse (UnknownCommand [] _ []) -> pure ()
          other -> assertFailure (describe other),
      testCase "arguments after a leaf pass through byte for byte" $
        expect ["external", "shikigami admin", "fake-admin", "--help", "--", "", "-x", "日本"] (resolve door ["admin", "--help", "--", "", "-x", "日本"]),
      testCase "a legacy verb with anything after it keeps every argument" $
        expect ["external", "shikigami", "fake-admin", "runs", "--help", "--", ""] (resolve door ["runs", "--help", "--", ""]),
      testCase "a table whose plane is also a legacy verb cannot be built" $
        assertBool "overlap" (isLeft (mkFrontDoor shikigamiProgramName "d" (plane "admin" adminRoute :| []) (Just (legacyOf ["admin"])) [])),
      testCase "a plane must be reserved and may not be a front-door verb" do
        assertBool "unreserved" (isLeft (mkFrontDoor shikigamiProgramName "d" (plane "runs" adminRoute :| []) Nothing []))
        assertBool "own verb" (isLeft (mkFrontDoor shikigamiProgramName "d" (plane "version" adminRoute :| []) Nothing []))
        assertBool "repeated" (isLeft (mkFrontDoor shikigamiProgramName "d" (plane "admin" adminRoute :| [plane "admin" adminRoute]) Nothing [])),
      testCase "the root help lists every plane, version and both options" do
        let help = renderHelp door []
        mapM_
          (\needle -> assertBool (Text.unpack needle) (needle `Text.isInfixOf` help))
          ["Usage: shikigami COMMAND", "Planes\n  local ", "  agent ", "  admin ", "This command\n  version ", "-h,--help", "--version", "'shikigami validate'"],
      testCase "a group's help lists its children under its own name" do
        let help = renderHelp door [word "agent"]
        assertBool (Text.unpack help) ("Usage: shikigami agent COMMAND" `Text.isPrefixOf` help)
        assertBool (Text.unpack help) ("  run " `Text.isInfixOf` help),
      testCase "a long description wraps at column 27" do
        let help = renderHelp door []
        assertBool (Text.unpack help) ("  local                    Routine agents on this machine, under your own\n                           authority\n" `Text.isInfixOf` help),
      testCase "the external parts are the routes in order, then the helpers" $
        map (\part -> (part.role, executableNameText part.executable)) (externalParts door)
          @?= [("agent run", "fake-agent-run"), ("admin", "fake-admin"), ("helper", "fake-helper")]
    ]
  where
    word = either (error . Text.unpack) id . mkCommandWord
    executable = either (error . Text.unpack) id . mkExecutableName
    plane name route = (word name, route)
    adminRoute = External "Operate a deployed service" (executable "fake-admin") "fake-server"
    native :: NativeCommand
    native _ _ = pure ()
    legacyOf verbs = LegacyVerbs {target = LegacyExternal (executable "fake-admin"), verbs = Set.fromList (map word verbs)}
    routes =
      plane "local" (Native "Routine agents on this machine, under your own authority" native)
        :| [ plane "agent" (Group "Run one declared agent once" (plane "run" (External "Run an agent" (executable "fake-agent-run") "fake-agent") :| [])),
             plane "admin" adminRoute
           ]
    build legacy = either (error . Text.unpack) id (mkFrontDoor shikigamiProgramName "Run and operate declared agents" routes legacy [executable "fake-helper"])
    door = build (Just (legacyOf ["validate", "runs", "wf"]))
    nativeDoor = build (Just LegacyVerbs {target = LegacyNative native, verbs = Set.fromList [word "validate"]})
    bareDoor = build Nothing

-- | A resolution as words, since a native command cannot be compared.
describe :: Resolution -> String
describe = Text.unpack . Text.unwords . describeWords

describeWords :: Resolution -> [Text]
describeWords = \case
  RunNative name _ arguments -> ["native", programNameText name] <> map Text.pack arguments
  RunExternal name executable arguments -> ["external", programNameText name, executableNameText executable] <> map Text.pack arguments
  ShowHelp path -> "help" : map commandWordText path
  ShowVersion -> ["front-door-version"]
  ReportVersions VersionText -> ["versions", "text"]
  ReportVersions VersionJson -> ["versions", "json"]
  Refuse _ -> ["refuse"]

expect :: [Text] -> Resolution -> Assertion
expect expected resolution = describeWords resolution @?= expected
