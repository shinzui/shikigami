-- A playbook bundle pinned to an older shikigami-schema commit.
let P =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/2b43a4ecdbfa0de33d3863275c4f8ba680d8da43/Playbook.dhall
        sha256:f5041f8c1d54a1be1c44a628a65955280bd6b74ebf12dc7a22a4a4e7c7cdade3

in  { main = "status"
    , playbooks =
      [ { name = "status"
        , steps =
          [ P.Step.Tool
              { id = "mori"
              , tool = "mori"
              , args = [ "status", "--json" ]
              , deadlineMinutes = 5
              }
          ]
        }
      ]
    }
    : P.Bundle
