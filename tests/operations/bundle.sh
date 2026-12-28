#!/usr/bin/env bash
# Assemble an immutable fixture and a native consumer for a matching host.
set -euo pipefail
umask 077
out="${1:?new directory for the kit}"
rev="${2:-$(git rev-parse HEAD)}"
git rev-parse --verify "$rev^{commit}" >/dev/null
mkdir "$out"
mkdir -p "$out"/{consumer,object,fixture/{agents/{proof,skills},schema,web}}
git rev-parse --verify "$rev^{commit}" > "$out/candidate"
git rev-parse HEAD > "$out/harness"
git -C schema archive HEAD | tar -xf - -C "$out/fixture/schema"
cp agents/proof/portable-note.dhall "$out/fixture/agents/proof/"
cp -R agents/skills/portable-note "$out/fixture/agents/skills/"
cp tests/operations/qualification/heartbeat.dhall "$out/"
cp tests/operations/{*.hurl,run.sh,qualification/browser.html} "$out/fixture/web/"
cp tests/operations/qualification/*.hs shikigami-server/test/OperationsClient.hs "$out/consumer/"
cp tests/operations/rehearse.sh "$out/"
cp -R contracts/operations/v1 "$out/"
cp docs/operations/shikigami-ui.md "$out/README.md"
hurlfmt --check "$out"/fixture/web/*.hurl
if grep -ERql -- 'BEGIN (OPENSSH |RSA |EC )?PRIVATE KEY|Bearer [[:alnum:]_.-]{24,}|"token"[ ]*:[ ]*"[[:alnum:]_.-]{24,}"' "$out"; then
  echo 'Refusing to package a credential' >&2
  exit 1
fi
# The owner fixture imports a private library. A preceding build of only
# the public executables may leave that library hidden in Cabal's environment.
cabal build -v0 shikigami-core:lib:internal
internal=$(jq -er '."install-plan"[]|select(."pkg-name"=="shikigami-core" and ."component-name"=="lib:internal")|.id' dist-newstyle/cache/plan.json)
cabal exec -v0 -- ghc -package-id "$internal" -v0 -threaded -Wall -XGHC2021 -XDerivingStrategies -XOverloadedStrings -XOverloadedRecordDot -XBlockArguments -XDuplicateRecordFields -XLambdaCase -i"$out/consumer" -outputdir "$out/object" "$out/consumer/Main.hs" -o "$out/driver"
