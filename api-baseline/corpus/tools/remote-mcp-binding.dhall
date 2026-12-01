-- A remote MCP server binding (docs/user/declared-tools.md, "Remote MCP servers").
let A = ../../../schema/Agent.dhall

let T = ../../../schema/Tools.dhall

in  T.Catalog::{
    , remoteMcp =
      [ T.RemoteMcpBinding::{
        , server = "weather"
        , endpoint = "https://mcp.example.com/mcp"
        , credentials = T.RemoteMcpCredentials::{ bearer = Some "WEATHER_MCP_TOKEN" }
        , tools =
          [ { remoteName = "forecast"
            , description = "Today's forecast for a city."
            , inputSchema = "{\"type\":\"object\",\"properties\":{\"city\":{\"type\":\"string\"}}}"
            , outputSchema = None Text
            , operationClass = A.OperationClass.Observation
            }
          ]
        }
      ]
    }
