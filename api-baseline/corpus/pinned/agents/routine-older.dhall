-- A routine agent written by an older `shikigami-local new`, pinned to a
-- second older commit. Routine.dhall imports ./Agent.dhall, which chains to
-- the same commit and is answered from the embedded schema too.
let R =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/b598d7e9fa67d46c7ba78b03b13eb9d460a2fb8e/Routine.dhall
        sha256:d9d350cb82f5c13402ea3b8c4fa7daa215f52210d0f75f41ee4214a941f07779

in  R.skill "pinned-routine" "skills/pinned-routine"
      // { capabilityOverlays = R.reads }
