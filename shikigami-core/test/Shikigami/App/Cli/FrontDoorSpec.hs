-- | Every rule of the front door's routing order, on a small table
-- ("Shikigami.App.Cli.FrontDoor").
module Shikigami.App.Cli.FrontDoorSpec (tests) where

import Data.Either (isLeft)
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.App.Cli
import Shikigami.App.Cli.Completions (shellName)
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
      testCase "completions prints a script, and refuses a missing or unknown shell" do
        expect ["script", "zsh"] (resolve door ["completions", "zsh"])
        expect ["script", "bash"] (resolve door ["--bash-completion-script", "/any/path"])
        expect ["script", "fish"] (resolve door ["--fish-completion-script", "x"])
        expect ["completions-help"] (resolve door ["completions", "--help"])
        expect ["refuse"] (resolve door ["completions"])
        expect ["refuse"] (resolve door ["completions", "tcsh"]),
      testCase "a completion request is read only from protocol options" do
        fmap (.index) (parseCompletionRequest (request 1 ["shikigami", "a"])) @?= Just 1
        fmap (.richness) (parseCompletionRequest ("--bash-completion-enriched" : request 1 ["shikigami", "a"])) @?= Just Enriched
        parseCompletionRequest ["--bash-completion-word", "x"] @?= Nothing
        parseCompletionRequest ("--json" : request 1 ["shikigami"]) @?= Nothing,
      testCase "every request the parser accepts is dispatched to completion, never to the legacy rule" $
        mapM_
          ( \arguments -> case dispatch door arguments of
              Complete _ _ -> pure ()
              Resolve other -> assertFailure (describe other)
          )
          [ request 1 ["shikigami", ""],
            request 2 ["shikigami", "validate", "x"],
            "--bash-completion-enriched" : "--bash-completion-command-desc-length" : "80" : request 1 ["shikigami", "l"]
          ],
      testCase "the cursor on the plane offers the planes with that prefix, in table order" $
        case complete 1 ["shikigami", "a"] of
          CompleteHere candidates typed -> do
            renderCandidates Plain candidates typed @?= "agent\nadmin\n"
            renderCandidates Enriched candidates typed @?= "agent\tRun one declared agent once\nadmin\tOperate a deployed service\n"
          other -> assertFailure (describeCompletion other),
      testCase "the root offers its own verbs and options but never a legacy verb" $
        case complete 1 ["shikigami", ""] of
          CompleteHere candidates _ -> do
            map fst candidates @?= ["local", "agent", "admin", "version", "completions", "--help", "--version"]
          other -> assertFailure (describeCompletion other),
      testCase "a group's child is completed by the front door" $
        case complete 2 ["shikigami", "agent", "r"] of
          CompleteHere candidates "r" -> map fst candidates @?= ["run"]
          other -> assertFailure (describeCompletion other),
      testCase "past an external leaf the request is rewritten for it" $
        case complete 3 ["shikigami", "admin", "runs", "sh"] of
          CompleteExternal name executable rewritten -> do
            programNameText name @?= "shikigami admin"
            executableNameText executable @?= "fake-admin"
            rewritten.index @?= 2
            rewritten.words @?= ["shikigami admin", "runs", "sh"]
          other -> assertFailure (describeCompletion other),
      testCase "past a group's leaf every route word leaves the request" $
        case complete 3 ["shikigami", "agent", "run", "--ag"] of
          CompleteExternal name _ rewritten -> do
            programNameText name @?= "shikigami agent run"
            (rewritten.index, rewritten.words) @?= (1, ["shikigami agent run", "--ag"])
          other -> assertFailure (describeCompletion other),
      testCase "past a native leaf the rewritten request keeps its enrichment" $
        case resolveCompletion door (requestOf ("--bash-completion-enriched" : request 2 ["shikigami", "local", "ru"])) of
          CompleteNative name _ rewritten -> do
            programNameText name @?= "shikigami local"
            encodeCompletionRequest rewritten
              @?= ["--bash-completion-enriched", "--bash-completion-index", "1", "--bash-completion-word", "shikigami local", "--bash-completion-word", "ru"]
          other -> assertFailure (describeCompletion other),
      testCase "a legacy verb or option sends the request unchanged to the legacy target" do
        case complete 2 ["shikigami", "runs", "sh"] of
          CompleteExternal name _ unchanged -> do
            programNameText name @?= "shikigami"
            unchanged.words @?= ["shikigami", "runs", "sh"]
          other -> assertFailure (describeCompletion other)
        case complete 3 ["shikigami", "--json", "wf", ""] of
          CompleteExternal _ _ unchanged -> unchanged.index @?= 3
          other -> assertFailure (describeCompletion other),
      testCase "the shells and version's option are completed by the front door" do
        case complete 2 ["shikigami", "completions", "z"] of
          CompleteHere candidates typed -> renderCandidates Plain candidates typed @?= "zsh\n"
          other -> assertFailure (describeCompletion other)
        case complete 2 ["shikigami", "version", ""] of
          CompleteHere candidates _ -> map fst candidates @?= ["--json"]
          other -> assertFailure (describeCompletion other),
      testCase "an unknown plane, a negative index and an index past the words complete nothing" do
        mapM_
          (\resolution -> case resolution of CompleteNothing -> pure (); other -> assertFailure (describeCompletion other))
          [complete 2 ["shikigami", "lcoal", "x"], complete (-1) ["shikigami"], complete 5 ["shikigami", "local"]],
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
    complete index words' = resolveCompletion door (requestOf (request index words'))
    nativeDoor = build (Just LegacyVerbs {target = LegacyNative native, verbs = Set.fromList [word "validate"]})
    bareDoor = build Nothing

request :: Int -> [String] -> [String]
request index words' = ["--bash-completion-index", show index] <> concatMap (\word -> ["--bash-completion-word", word]) words'

requestOf :: [String] -> CompletionRequest
requestOf arguments = maybe (error ("not a completion request: " <> show arguments)) id (parseCompletionRequest arguments)

describeCompletion :: CompletionResolution -> String
describeCompletion = \case
  CompleteHere candidates typed -> "here " <> show candidates <> " " <> typed
  CompleteNative name _ rewritten -> "native " <> Text.unpack (programNameText name) <> " " <> show rewritten
  CompleteExternal name _ rewritten -> "external " <> Text.unpack (programNameText name) <> " " <> show rewritten
  CompleteNothing -> "nothing"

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
  PrintCompletions shell -> ["script", shellName shell]
  ShowCompletionsHelp -> ["completions-help"]

expect :: [Text] -> Resolution -> Assertion
expect expected resolution = describeWords resolution @?= expected
