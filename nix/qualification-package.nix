# Build one frozen Cabal graph, including all seven application packages. The
# source lock is generated from the qualified solve, not an independent Nix solve.
{ pkgs, lib, source, schema, gitRev, workspaceFixture ? null, dependenciesOnly ? false, buildCache ? null, machineDaemon ? false, packExecutables ? [ ] }:
let
  effectiveRev = if dependenciesOnly then "dependencies" else gitRev;
  # The schema's Dhall files, without the published repository's own Mori
  # registration (mori.dhall) and README.
  installSchema = ''
    (cd ${schema} && find . -name '*.dhall' ! -path ./mori.dhall) | while read -r file; do
      install -D -m 0644 "${schema}/$file" "$out/share/shikigami/schema/$file"
    done
  '';
  lock = builtins.fromJSON (builtins.readFile ./qualification/cohort.json);
  deadlineGuard = import ./workspace-deadline.nix { inherit pkgs; };
  repositories = lib.mapAttrs (_: pin: builtins.fetchTree pin) lock.repositories;
  packageNames = builtins.attrNames lock.packages;
  stagePackage = name:
    let
      package = lock.packages.${name};
      src = package.source;
      destination = "packages/${name}";
    in
    if src.type == "local" then
      if dependenciesOnly then
        let manifest = builtins.path { path = source + "/${src.path}/${name}.cabal"; name = "qualification-${name}.cabal"; };
        in ''
          mkdir -p ${destination}
          cp ${manifest} ${destination}/${name}.cabal
        ''
      else ''
        cp -R ${source}/${src.path} ${destination}
      ''
    else if src.type == "hackage" then
      let archive = pkgs.fetchurl { inherit (src) url hash; };
      in ''
        mkdir -p ${destination}
        tar -xzf ${archive} --strip-components=1 -C ${destination}
        cp metadata/${name}.cabal ${destination}/${name}.cabal
      ''
    else if src.type == "github" then ''
      cp -R ${repositories.${src.repository}.outPath}/${src.subdir} ${destination}
    ''
    else if src.type == "vendored" then
      let archive = ./qualification + "/${src.path}";
      in assert builtins.hashFile "sha256" archive == src.sha256; ''
        mkdir -p ${destination}
        tar -xf ${archive} --strip-components=1 -C ${destination} ${src.subdir}
      ''
    else throw "unsupported qualification source ${src.type}";
  # Restore pre-restriction descriptor bytes before rechecking the frozen solve.
  restoreDescriptor = name:
    let
      src = lock.packages.${name}.source;
      destination = "packages/${name}/${name}.cabal";
    in
    if src.type == "hackage" then ''
      cp metadata/${name}.cabal ${destination}
    '' else if src.type == "github" then
      let manifest = builtins.path { path = repositories.${src.repository}.outPath + "/${src.subdir}/${name}.cabal"; name = "qualification-original-${name}.cabal"; };
      in ''
        cp ${manifest} ${destination}
      ''
    else if src.type == "vendored" then ''
      tar -xOf ${./qualification + "/${src.path}"} ${src.subdir}/${name}.cabal > ${destination}
    '' else throw "unsupported cached descriptor source ${src.type}";
  project = pkgs.writeText "qualification-cabal.project" (''
    packages: packages/*/*.cabal
    active-repositories: :none
    with-compiler: ghc-9.12.4
    tests: False
    benchmarks: False
    allow-newer: kioku-core:baikai, kioku-core:baikai-claude, kioku-core:baikai-openai, kioku-core:baikai-effectful
  '' + lib.concatMapStrings
    (name:
      let
        flags = lock.packages.${name}.flags;
        flagNames = builtins.attrNames flags;
      in
      lib.optionalString (flagNames != [ ]) (
        ''
          package ${name}
            flags: ${lib.concatMapStringsSep " " (flag: (if flags.${flag} then "+" else "-") + flag) flagNames}
        ''
      ))
    packageNames + ''
    package blake3
      ghc-options: -optc-DBLAKE3_USE_NEON=0
    package shikigami-migrations
      ghc-options: "-DGIT_HASH=\"${effectiveRev}\""
    package shikigami-client
      ghc-options: "-DGIT_HASH=\"${effectiveRev}\""
    package shikigami-core
      ghc-options: "-DGIT_HASH=\"${effectiveRev}\""
  '');
  # Every package staged from this repository: the seven application
  # packages and the packs the workspace fixture links.
  localPackages = builtins.filter (name: lock.packages.${name}.source.type == "local") packageNames;
  applicationPackages = builtins.filter (name: lib.hasPrefix "shikigami-" name) packageNames;
  # The Kikan distribution's supervisor decides launches with the Kikan-En
  # authority, which the stock supervisor no longer composes. The shikigami
  # front door executes shikigami-admin beside it, so the administration
  # command comes first (docs/adr/0145).
  prototypeExecutables = [ "shikigami-admin" "shikigami" "shikigami-migrate" "shikigami-workspace-collector" "shikigami-workspace-supervisor" "kikan-shikigami-workspace-supervisor" ];
  buildTargets =
    # The machine daemon is a pack distribution, outside the seven
    # application packages and the fixture's executables (plan 121).
    if machineDaemon then [ "exe:shikigami-machine" "exe:shikigami-workspace-collector" ]
    # Central executables of the pack distributions (plan 122): the machine
    # gateway and admin command, and the Kikan distribution's worker.
    else if packExecutables != [ ] then map (name: "exe:${name}") packExecutables
    # The production runtime builds only the application packages; the
    # fixture's dependency build also names the packs it links, so Cabal
    # can build only their dependencies.
    else if workspaceFixture == null then applicationPackages
    else if dependenciesOnly then localPackages ++ [ "workspace-linux-fixture" ]
    else map (name: "exe:${name}") (prototypeExecutables ++ [ "shikigami-workspace-prototype" ]);
in
assert lock.compiler == "ghc-9.12.4";
assert builtins.length applicationPackages == 7;
pkgs.stdenv.mkDerivation {
  pname = if machineDaemon then "shikigami-machine" else if packExecutables != [ ] then (if builtins.length packExecutables == 1 then builtins.head packExecutables else "shikigami-machine-central") else if dependenciesOnly then "shikigami-qualification-dependencies" else if workspaceFixture == null then "shikigami-runtime" else "shikigami-workspace-prototype";
  version = "0.1.0.0-${effectiveRev}";
  dontUnpack = true;
  # Match mori://NixOS/nixpkgs, path
  # pkgs/development/haskell-modules/generic-builder.nix (artifact URI pending):
  # compile-time text embedding also decodes through the locale.
  env = { LANG = "en_US.UTF-8"; }
    // lib.optionalAttrs (pkgs.stdenv.buildPlatform.libc == "glibc") {
    LOCALE_ARCHIVE = "${pkgs.buildPackages.glibcLocales}/lib/locale/locale-archive";
  };
  nativeBuildInputs = [ pkgs.haskell.compiler.ghc9124 pkgs.cabal-install pkgs.pkg-config pkgs.git pkgs.python3 pkgs.makeWrapper ];
  buildInputs = [ pkgs.zlib pkgs.rdkafka pkgs.postgresql_18 pkgs.postgresql_18.dev pkgs.openssl.dev pkgs.curl.dev ]
    ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.systemd.dev ];
  configurePhase = ''
    runHook preConfigure
    export CABAL_DIR="$TMPDIR/cabal"
    export HOME="$TMPDIR/home"
    export GHC_ENVIRONMENT=-
    ${lib.optionalString (buildCache != null) ''
      tar -xzf ${buildCache}/build-cache.tar.gz
      chmod -R u+w packages dist-newstyle cabal home metadata
      # Application sources are always replaced, including deleted files.
      ${lib.concatMapStrings (name: "rm -rf packages/${name}\n") localPackages}
      rm -rf packages/workspace-linux-fixture
    ''}
    mkdir -p "$CABAL_DIR" "$HOME" packages metadata
    tar -xzf ${./qualification/metadata.tar.gz} -C metadata
    touch "$CABAL_DIR/config"
    ${if buildCache == null then lib.concatMapStrings stagePackage packageNames else lib.concatMapStrings restoreDescriptor (builtins.filter (name: !(builtins.elem name localPackages)) packageNames) + lib.concatMapStrings stagePackage localPackages}
    ${lib.optionalString (workspaceFixture != null) (
      if dependenciesOnly then
        let manifest = builtins.path { path = workspaceFixture + "/workspace-linux-fixture.cabal"; name = "qualification-workspace-linux-fixture.cabal"; };
        in ''
          mkdir -p packages/workspace-linux-fixture
          cp ${manifest} packages/workspace-linux-fixture/workspace-linux-fixture.cabal
        ''
      else ''
        cp -R ${workspaceFixture} packages/workspace-linux-fixture
      ''
    )}
    chmod -R u+w packages
    cp ${project} cabal.project
    cp ${./qualification/cohort.json} cohort.json
    python3 ${../tools/qualification/verify-cohort.py} --lock cohort.json --packages packages --restrict-components
    ${lib.optionalString (!dependenciesOnly) ''
      # The schema submodule, beside the staged packages: shikigami-core embeds
      # it as ../schema. A restored build cache carries the previous tree.
      rm -rf packages/schema
      cp -R ${schema} packages/schema
      chmod -R u+w packages/schema
    ''}
    runHook postConfigure
  '';
  buildPhase = ''
    runHook preBuild
    cabal build --offline ${lib.optionalString dependenciesOnly "--only-dependencies"} -j"$NIX_BUILD_CORES" ${lib.concatStringsSep " " buildTargets}
    runHook postBuild
  '';
  installPhase =
    if machineDaemon then ''
      runHook preInstall
      mkdir -p "$out/bin" "$out/share/shikigami/schema"
      cp "$(cabal list-bin --offline exe:shikigami-machine)" "$out/bin/shikigami-machine"
      # A process image names the collector (run on the host) and the
      # deadline guard (copied into the image root with its closure).
      cp "$(cabal list-bin --offline exe:shikigami-workspace-collector)" "$out/bin/shikigami-workspace-collector"
      ln -s ${deadlineGuard}/bin/shikigami-workspace-deadline "$out/bin/shikigami-workspace-deadline"
      cp ${schema}/LocalOperator.dhall "$out/share/shikigami/schema/LocalOperator.dhall"
      cp cohort.json "$out/share/shikigami/cohort.json"
      runHook postInstall
    '' else if packExecutables != [ ] then ''
      runHook preInstall
      mkdir -p "$out/bin" "$out/share/shikigami"
      # A worker reads the runtime topology from the core data directory,
      # as the stock worker does.
      cp ${source}/shikigami-core/data/shikigami.topology.json "$out/share/shikigami/"
      for executable in ${lib.concatStringsSep " " packExecutables}; do
        cp "$(cabal list-bin --offline exe:$executable)" "$out/bin/$executable"
        wrapProgram "$out/bin/$executable" --set-default shikigami_core_datadir "$out/share/shikigami"
      done
      ${installSchema}
      cp cohort.json "$out/share/shikigami/cohort.json"
      runHook postInstall
    '' else if dependenciesOnly then ''
      runHook preInstall
      mkdir -p "$out"
      tar -czf "$out/build-cache.tar.gz" packages dist-newstyle cabal home metadata
      cp cohort.json "$out/cohort.json"
      runHook postInstall
    '' else ''
      runHook preInstall
      mkdir -p "$out/bin" "$out/share/shikigami"
      cp ${source}/shikigami-core/data/shikigami.topology.json "$out/share/shikigami/"
      ln -s ${deadlineGuard}/bin/shikigami-workspace-deadline "$out/bin/shikigami-workspace-deadline"
      for executable in ${if workspaceFixture != null then lib.concatStringsSep " " prototypeExecutables else ''shikigami-admin shikigami shikigami-server shikigami-worker shikigami-migrate \
        shikigami-scheduler \
        shikigami-local shikigami-agent-run shikigami-run-behavior shikigami-agent-launch shikigami-openapi shikigami-client \
        shikigami-workspace-collector shikigami-workspace-supervisor''}; do
        cp "$(cabal list-bin --offline exe:$executable)" "$out/bin/$executable"
        case "$executable" in
          shikigami-admin|shikigami-server|shikigami-worker|shikigami-scheduler)
            wrapProgram "$out/bin/$executable" --set-default shikigami_core_datadir "$out/share/shikigami"
            ;;
        esac
        case "$executable" in
          # The front door's script completes every plane, so the plane
          # binaries and helpers get none: a script per binary would
          # register completion for a name a person no longer types.
          shikigami-openapi|shikigami-workspace-collector|shikigami-workspace-supervisor|kikan-shikigami-workspace-supervisor) ;;
          shikigami-admin|shikigami-client|shikigami-migrate|shikigami-local|shikigami-agent-launch) ;;
          *)
            mkdir -p "$out/share/bash-completion/completions" "$out/share/zsh/site-functions" "$out/share/fish/vendor_completions.d"
            "$out/bin/$executable" --bash-completion-script "$out/bin/$executable" +RTS -N2 -RTS > "$out/share/bash-completion/completions/$executable"
            "$out/bin/$executable" --zsh-completion-script "$out/bin/$executable" +RTS -N2 -RTS > "$out/share/zsh/site-functions/_$executable"
            "$out/bin/$executable" --fish-completion-script "$out/bin/$executable" +RTS -N2 -RTS > "$out/share/fish/vendor_completions.d/$executable.fish"
            ;;
        esac
      done
      ${lib.optionalString (workspaceFixture != null) ''
        cp "$(cabal list-bin --offline exe:shikigami-workspace-prototype)" "$out/bin/shikigami-workspace-prototype"
      ''}
      ${installSchema}
      mkdir -p "$out/share/shikigami/fixtures"
      cp -R ${source}/fixtures/qualification "$out/share/shikigami/fixtures/qualification"
      chmod -R u+w "$out/share/shikigami/fixtures"
      substituteInPlace "$out/share/shikigami/fixtures/qualification/agents/service-health-reporter.dhall" \
        "$out/share/shikigami/fixtures/qualification/agents/service-health-observer.dhall" \
        --replace-fail "fixtures/qualification/skills/service-health" "$out/share/shikigami/fixtures/qualification/skills/service-health"
      cp -R ${source}/shikigami-api/test/hurl "$out/share/shikigami/api-hurl"
      cp cohort.json "$out/share/shikigami/cohort.json"
      runHook postInstall
    '';
  passthru = { inherit applicationPackages; };
  meta.platforms = [ "aarch64-darwin" "x86_64-linux" "aarch64-linux" ];
}
