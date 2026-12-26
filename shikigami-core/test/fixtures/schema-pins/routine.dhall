-- Routine.dhall imports ./Agent.dhall, which chains to a trust-root URL.
let R =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/94037686e69a2adc530361b6fdafb1a2336cec4c/Routine.dhall
        sha256:d9d350cb82f5c13402ea3b8c4fa7daa215f52210d0f75f41ee4214a941f07779

in  R.skill "schema-routine" "skills/schema-routine"
