-- Declared CLI tools of the mori keiro and DDD adoption campaign. Tool steps
-- run them; coding agents may run them through the gate, and nothing else.
let A = ../../../schema/Agent.dhall

let any = \(words : List Text) -> A.pattern words A.Trailing.AnyTrailing

let tool =
      \(name : Text) ->
      \(operationClass : A.OperationClass) ->
      \(allow : List A.ArgumentPattern) ->
        A.Tool.CliTool
          A.CliTool::{
          , name
          , executable = A.ExecutableRef.OnPath name
          , allow
          , operationClass
          , limits = Some { timeoutSeconds = 600, outputBytes = 4194304 }
          }

in  [ tool
        "git"
        A.OperationClass.Observation
        [ any [ "rev-parse" ]
        , any [ "status" ]
        , any [ "log" ]
        , any [ "diff" ]
        , any [ "show" ]
        , any [ "grep" ]
        , any [ "ls-files" ]
        ]
    , tool
        "mori"
        A.OperationClass.IdempotentMutation
        [ any [ "status" ]
        , any [ "validate" ]
        , any [ "help" ]
        , any [ "path" ]
        , any [ "schema", "pin" ]
        , any [ "schema", "upgrade" ]
        , any [ "schema", "migrate" ]
        , any [ "schema", "print" ]
        , any [ "identity", "show" ]
        , any [ "identity", "mint" ]
        , any [ "keiro" ]
        , any [ "ddd" ]
        , any [ "extension", "query" ]
        , any [ "registry", "show" ]
        , any [ "registry", "docs" ]
        , any [ "registry", "dependents" ]
        , any [ "registry", "concepts" ]
        , any [ "register" ]
        ]
    , tool "keiro-inventory" A.OperationClass.Observation [ any ([] : List Text) ]
    , tool "jq" A.OperationClass.Observation [ any ([] : List Text) ]
    ]
