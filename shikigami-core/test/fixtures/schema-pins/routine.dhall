-- Routine.dhall imports ./Agent.dhall, which chains to a trust-root URL.
let R =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/0e69a1b17bfaba966565b4d9441512193fc1033a/Routine.dhall
        sha256:d9d350cb82f5c13402ea3b8c4fa7daa215f52210d0f75f41ee4214a941f07779

in  R.skill "schema-routine" "skills/schema-routine"
