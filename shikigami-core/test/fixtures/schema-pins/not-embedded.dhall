-- Names a schema file this binary does not embed.
let F =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/c3863fe869eb4dc27d20fe949b6d2cad6d08f081/Future.dhall
        sha256:55f88d2c3b6af71d5a4e002f4d6217f138306702cbc9b38709b9b8b8b28e6058

in  F.Agent::{ name = "schema-pinned" }
