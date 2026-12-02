-- | The pack value: it composes beside the builtin pack, owns the machine
-- and relay settings, each validated strictly, and registers the
-- @machines@ workspace site.
module MachinePack.PackSpec (tests) where

import Control.Monad (forM_)
import Data.Aeson (Value (String), decode)
import Data.ByteString.Lazy qualified as Lazy
import Data.Either (isLeft, isRight)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Maybe (fromMaybe)
import MachinePack (machinePack)
import MachinePack.Protocol (heartbeatSecondsNumber)
import MachinePack.Setting
import Shikigami.Flow.Builtin (builtinPack)
import Shikigami.Flow.Pack
import Shikigami.Pack.Setting (packSettingsFromList)
import Shikigami.Workspace.Site (WorkspaceSiteRegistration (..), siteProviderText)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "the machine pack"
    [ testCase "the pack composes beside the builtin pack and twice is refused" do
        _ <- either (assertFailure . show) pure (composeFlowRegistry [builtinPack, machinePack])
        flowPackNameText machinePack.name @?= "machines"
        case composeFlowRegistry [builtinPack, machinePack, machinePack] of
          Left errors -> assertBool "the duplicate is named" (DuplicatePackName machinePack.name `elem` NonEmpty.toList errors)
          Right _ -> assertFailure "a pack composed twice must be refused",
      testCase "the pack declares its six keys and their variables, and the machines site" do
        [(setting.key, setting.environment) | setting <- machinePack.settings]
          @?= [ (machinesGatewayKey, "SHIKIGAMI_MACHINES_GATEWAY"),
                (machinesDaemonKey, "SHIKIGAMI_MACHINES_DAEMON"),
                ("machines.relay.wait_seconds", "SHIKIGAMI_MACHINES_RELAY_WAIT_SECONDS"),
                ("machines.relay.command_seconds", "SHIKIGAMI_MACHINES_RELAY_COMMAND_SECONDS"),
                ("machines.relay.gateway_fallback_seconds", "SHIKIGAMI_MACHINES_RELAY_GATEWAY_FALLBACK_SECONDS"),
                ("machines.relay.adapter_fallback_seconds", "SHIKIGAMI_MACHINES_RELAY_ADAPTER_FALLBACK_SECONDS")
              ]
        [siteProviderText registration.provider | registration <- machinePack.workspaceSites] @?= ["machines"],
      testCase "the relay settings default to the contract and refuse a faster fallback" do
        relaySettingsFrom (packSettingsFromList []) @?= defaultRelaySettings
        let configured = relaySettingsFrom (packSettingsFromList [("machines.relay.wait_seconds", String "30"), ("machines.relay.gateway_fallback_seconds", String "10")])
        (configured.waitSeconds, configured.gatewayFallbackSeconds, configured.adapterFallbackSeconds) @?= (30, 10, 2)
        forM_ [(key, value) | setting <- relaySettings, let { key = setting.key }, value <- ["0", "86401", "fast", ""]] \(key, value) ->
          case [setting | setting <- relaySettings, setting.key == key] of
            [setting] -> assertBool (show (key, value)) (isLeft (setting.validate (String value)))
            _ -> assertFailure "one setting per key"
        forM_ [(setting, value) | setting <- relaySettings, value <- ["4"], setting.key == "machines.relay.gateway_fallback_seconds"] \(setting, value) ->
          assertBool "the gateway never polls faster than every 5 seconds" (isLeft (setting.validate (String value))),
      testCase "a gateway object validates, with defaults" do
        let value = json "{\"certificate\":\"/etc/shikigami/gateway.pem\",\"privateKey\":\"/etc/shikigami/gateway.key\"}"
        assertBool "valid" (isRight (gatewaySetting.validate value))
        case gatewaySettingsFrom (packSettingsFromList [(machinesGatewayKey, value)]) of
          Just settings -> do
            settings.port @?= 8443
            settings.bind @?= "0.0.0.0"
            heartbeatSecondsNumber settings.heartbeatSeconds @?= 30
            settings.maxSessions @?= 256
          Nothing -> assertFailure "the validated value decodes",
      testCase "bad gateway values refuse" do
        forM_
          [ "{\"certificate\":\"gateway.pem\",\"privateKey\":\"/k\"}",
            "{\"certificate\":\"/c\"}",
            "{\"certificate\":\"/c\",\"privateKey\":\"/k\",\"port\":0}",
            "{\"certificate\":\"/c\",\"privateKey\":\"/k\",\"heartbeatSeconds\":2}",
            "{\"certificate\":\"/c\",\"privateKey\":\"/k\",\"maxSessions\":1025}",
            "{\"certificate\":\"/c\",\"privateKey\":\"/k\",\"tls\":true}"
          ]
          \document -> assertBool (show document) (isLeft (gatewaySetting.validate (json document))),
      testCase "a daemon object validates, and bad ones refuse" do
        let fingerprint = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
            good = "{\"stateDirectory\":\"/var/lib/shikigami-machine\",\"gatewayHost\":\"central.example\",\"gatewayFingerprint\":\"" <> fingerprint <> "\"}"
        assertBool "valid" (isRight (daemonSetting.validate (json good)))
        fmap (.gatewayPort) (daemonSettingsFrom (packSettingsFromList [(machinesDaemonKey, json good)])) @?= Just 8443
        forM_
          [ "{\"stateDirectory\":\"state\",\"gatewayHost\":\"h\",\"gatewayFingerprint\":\"" <> fingerprint <> "\"}",
            "{\"stateDirectory\":\"/s\",\"gatewayHost\":\"h\",\"gatewayFingerprint\":\"abc\"}",
            "{\"stateDirectory\":\"/s\",\"gatewayHost\":\"\",\"gatewayFingerprint\":\"" <> fingerprint <> "\"}",
            "{\"stateDirectory\":\"/s\",\"gatewayHost\":\"h\",\"gatewayFingerprint\":\"" <> fingerprint <> "\",\"token\":\"x\"}"
          ]
          \document -> assertBool (show document) (isLeft (daemonSetting.validate (json document)))
    ]
  where
    json :: Lazy.ByteString -> Value
    json = fromMaybe (error "test JSON") . decode
