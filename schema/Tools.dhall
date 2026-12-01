-- The operator's tools file, $XDG_CONFIG_HOME/shikigami/tools.dhall (EP-3 of
-- MasterPlan 22). Optional: a declared CLI tool runs on the operator's grant
-- of the declaration. A ceiling of the same name bounds the declaration.
let A = ./Agent.dhall

let CliToolCeiling =
      { name : Text
      , executable : A.ExecutableRef
      , allow : List A.ArgumentPattern
      , maximumOperationClass : A.OperationClass
      }

-- An MCP server binding (ADR-65): the stdio transport and the approved tools.
-- inputSchema is the approved JSON schema as text, exactly as the server
-- reports it (shikigami-local mcp prints it).
let McpArgument = < LiteralArgument : Text | WorkspaceRootArgument >

let ApprovedMcpTool =
      { remoteName : Text
      , description : Text
      , inputSchema : Text
      , operationClass : A.OperationClass
      }

let McpBinding =
      { server : Text
      , command : Text
      , arguments : List McpArgument
      , environment : List Text
      , tools : List ApprovedMcpTool
      }

-- A remote MCP server binding (plan 142): an HTTP endpoint, the protocol
-- profile, credential references and limits, and the approved tools. Only
-- Observation tools run remotely, in a Skill. A credential is named by the
-- environment variable that holds it; the value is read on every request and
-- never stored, recorded or part of the binding's revision. The endpoint must
-- use https (plain http only on a loopback host) and must not embed
-- credentials. outputSchema is the approved output schema as text, when the
-- server declares one (shikigami-local mcp prints both).
let RemoteMcpProfile =
      < Auto | ModernOnly | LegacyStreamableHttp | LegacyHttpSse >

let RemoteMcpLimits =
      { Type =
          { connectSeconds : Natural
          , requestSeconds : Natural
          , maxResponseBytes : Natural
          , discoveryPages : Natural
          , discoveryTools : Natural
          , discoveryBytes : Natural
          , discoverySeconds : Natural
          }
      , default =
        { connectSeconds = 30
        , requestSeconds = 60
        , maxResponseBytes = 4194304
        , discoveryPages = 10
        , discoveryTools = 512
        , discoveryBytes = 4194304
        , discoverySeconds = 60
        }
      }

let CredentialHeader = { name : Text, reference : Text }

let RemoteMcpCredentials =
      { Type = { bearer : Optional Text, headers : List CredentialHeader }
      , default = { bearer = None Text, headers = [] : List CredentialHeader }
      }

let ApprovedRemoteMcpTool =
      { remoteName : Text
      , description : Text
      , inputSchema : Text
      , outputSchema : Optional Text
      , operationClass : A.OperationClass
      }

let RemoteMcpBinding =
      { Type =
          { server : Text
          , endpoint : Text
          , profile : RemoteMcpProfile
          , credentials : RemoteMcpCredentials.Type
          , limits : RemoteMcpLimits.Type
          , tools : List ApprovedRemoteMcpTool
          }
      , default =
        { profile = RemoteMcpProfile.Auto
        , credentials = RemoteMcpCredentials.default
        , limits = RemoteMcpLimits.default
        }
      }

let Catalog =
      { Type =
          { cli : List CliToolCeiling
          , mcp : List McpBinding
          , remoteMcp : List RemoteMcpBinding.Type
          }
      , default =
        { cli = [] : List CliToolCeiling
        , mcp = [] : List McpBinding
        , remoteMcp = [] : List RemoteMcpBinding.Type
        }
      }

in  { CliToolCeiling
    , McpArgument
    , ApprovedMcpTool
    , McpBinding
    , RemoteMcpProfile
    , RemoteMcpLimits
    , CredentialHeader
    , RemoteMcpCredentials
    , ApprovedRemoteMcpTool
    , RemoteMcpBinding
    , Catalog
    }
