# flake.module.nix — project-specific flake-parts customizations.
#
# seihou does NOT manage this file: it is never regenerated or overwritten by
# `seihou run` or module migrations, so changes here survive template upgrades
# without conflict. See flake.module.nix.example for the full option reference.
#
# NOTE: Nix flakes only see git-tracked files, so this file must be `git add`ed
# for flake.nix's `builtins.pathExists ./flake.module.nix` import to pick it up.
{ inputs, lib, ... }:
{
  perSystem = { pkgs, config, ... }:
    let
      # Documentation and qualification logs are not compilation inputs. Retain
      # every package tree plus the installed fixture assets, so evidence
      # updates do not invalidate a cold runtime build. The schema is the
      # `schema` submodule, which a flake source does not carry: it comes from
      # the shikigami-schema-src input instead.
      runtimeSource = builtins.path {
        name = "shikigami-runtime-source";
        path = inputs.self;
        filter = path: type:
          let
            relative = lib.removePrefix "${inputs.self}/" (toString path);
            top = builtins.head (lib.splitString "/" relative);
          in
          toString path == toString inputs.self
          || (builtins.elem top [
            "shikigami-agent"
            "shikigami-api"
            "shikigami-core"
            "shikigami-client"
            "shikigami-migrations"
            "shikigami-server"
            "shikigami-workers"
          ])
          # The packs the cohort stages: those the workspace fixture, the Kikan
          # distribution's supervisor and the machine daemon link.
          || relative == "packs"
          || builtins.elem (lib.concatStringsSep "/" (lib.take 2 (lib.splitString "/" relative))) qualificationPacks
          || relative == "fixtures"
          || relative == "fixtures/qualification"
          || lib.hasPrefix "fixtures/qualification/" relative;
      };
      qualificationPacks = lib.mapAttrsToList (_: package: package.source.path)
        (lib.filterAttrs (_: package: package.source.type == "local" && lib.hasPrefix "packs/" package.source.path)
          (builtins.fromJSON (builtins.readFile ./nix/qualification/cohort.json)).packages);
      runtime = import ./nix/qualification-package.nix {
        inherit pkgs lib;
        source = runtimeSource;
        schema = inputs.shikigami-schema-src;
        gitRev = builtins.substring 0 7 (inputs.self.rev or "dirty");
      };
      packExecutables = names: import ./nix/qualification-package.nix {
        inherit pkgs lib;
        source = runtimeSource;
        schema = inputs.shikigami-schema-src;
        gitRev = builtins.substring 0 7 (inputs.self.rev or "dirty");
        buildCache = config.packages.shikigami-qualification-dependencies;
        packExecutables = names;
      };
      role = binary: pkgs.runCommand binary { } ''
        mkdir -p "$out/bin"
        ln -s ${runtime}/bin/${binary} "$out/bin/${binary}"
        ln -s ${runtime}/share "$out/share"
        ${lib.optionalString (binary == "shikigami") ''
          ln -s ${runtime}/bin/shikigami-agent-launch "$out/bin/shikigami-agent-launch"
        ''}
      '';
      localOperator = pkgs.runCommand "shikigami-local" { } ''
        mkdir -p "$out/bin"
        for executable in shikigami-local shikigami-agent-run shikigami-agent-launch shikigami-migrate; do
          ln -s "${runtime}/bin/$executable" "$out/bin/$executable"
        done
        ln -s ${runtime}/share "$out/share"
      '';
    in
    {
      # librdkafka: the C library hw-kafka-client / kafka-effectful link against
      # (EP-3 --republish-topic and EP-4's activity.v1 stream consumer).
      # curl.dev supplies libcurl.pc, which PostgreSQL 18.6's libpq.pc now names
      # in Requires.private and postgresql-libpq checks during configuration.
      haskellProject.extraDevPackages = [ pkgs.curl.dev pkgs.hurl pkgs.rdkafka ]
        ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.systemd.dev ];

      # The managed default assumes a conventional root Cabal package. This
      # workspace deliberately has several packages instead, so provide a
      # dependency-free compatibility source. The deployment exports below
      # remain the authoritative multi-package runtime surface.
      haskellProject.packageSource = pkgs.writeTextDir "shikigami.cabal" ''
        cabal-version: 3.0
        name: shikigami
        version: 0
        build-type: Simple
        library
          exposed-modules: ShikigamiCompat
          build-depends: base
          default-language: GHC2021
      '';

      # Git metadata is unavailable after the flake source is copied into the Nix
      # store. Inject the same seven-character build identity that local Cabal
      # builds obtain from githash's Template Haskell splice.
      packages.default = lib.mkForce (role "shikigami");
      packages.shikigami = role "shikigami";
      packages.shikigami-server = role "shikigami-server";
      packages.shikigami-worker = role "shikigami-worker";
      packages.shikigami-migrate = role "shikigami-migrate";
      packages.shikigami-scheduler = role "shikigami-scheduler";
      packages.shikigami-agent-launch = role "shikigami-agent-launch";
      packages.shikigami-local = localOperator;
      packages.shikigami-workspace-collector = role "shikigami-workspace-collector";
      packages.shikigami-workspace-supervisor = role "shikigami-workspace-supervisor";
      packages.shikigami-workspace-deadline = import ./nix/workspace-deadline.nix { inherit pkgs; };
      packages.shikigami-runtime = runtime;
      packages.shikigami-baikai-contracts = import ./nix/baikai-contracts.nix {
        inherit pkgs lib;
        source = runtimeSource;
      };
      checks.shikigami-local-install = pkgs.runCommand "shikigami-local-install" { nativeBuildInputs = [ pkgs.git ]; } ''
        export XDG_CONFIG_HOME="$TMPDIR/config"
        export PATH="${localOperator}/bin:$PATH"
        git init -q "$TMPDIR/unrelated"
        cd "$TMPDIR/unrelated"
        for executable in shikigami-local shikigami-agent-run shikigami-agent-launch shikigami-migrate; do
          "$executable" --version +RTS -N2 -RTS
        done
        shikigami-migrate plan +RTS -N2 -RTS > migration-plan
        grep -F 'shikigami depends=' migration-plan
        test -f "${runtime}/share/shikigami/schema/Routine.dhall"
        # `new` imports the prelude from shikigami-schema at the embedded
        # commit, with its hash; `schema pin` prints the same import offline.
        shikigami-local new install-smoke +RTS -N2 -RTS
        shikigami-local schema pin +RTS -N2 -RTS > schema-pin
        url="$(grep -F '/Routine.dhall' schema-pin | tr -d ' ')"
        case "$url" in https://raw.githubusercontent.com/shinzui/shikigami-schema/*/Routine.dhall) ;; *) echo "unexpected pin: $url"; exit 1 ;; esac
        grep -F "$url" "$XDG_CONFIG_HOME/shikigami/agents/install-smoke.dhall"
        grep -F "sha256:" "$XDG_CONFIG_HOME/shikigami/agents/install-smoke.dhall"
        test -f "$XDG_CONFIG_HOME/shikigami/agents/skills/install-smoke/SKILL.md"
        touch "$out"
      '';
      # Reuse only the frozen dependency build. Application and fixture sources
      # are replaced and rebuilt by Cabal/GHC for each prototype candidate.
      packages.shikigami-qualification-dependencies = import ./nix/qualification-package.nix {
        inherit pkgs lib;
        source = runtimeSource;
        schema = inputs.shikigami-schema-src;
        gitRev = "dependencies";
        workspaceFixture = ./tests/workspace/prototype;
        dependenciesOnly = true;
      };
      # Fixture data and the test issuer never enter the production runtime.
      packages.shikigami-workspace-prototype = import ./nix/qualification-package.nix {
        inherit pkgs lib;
        source = runtimeSource;
        schema = inputs.shikigami-schema-src;
        gitRev = builtins.substring 0 7 (inputs.self.rev or "dirty");
        workspaceFixture = ./tests/workspace/prototype;
        buildCache = config.packages.shikigami-qualification-dependencies;
      };

      # The machine daemon (MasterPlan 21) for enrolled machines, built from
      # the same frozen source and lock as the runtime and the fixture.
      packages.shikigami-machine = import ./nix/qualification-package.nix {
        inherit pkgs lib;
        source = runtimeSource;
        schema = inputs.shikigami-schema-src;
        gitRev = builtins.substring 0 7 (inputs.self.rev or "dirty");
        buildCache = config.packages.shikigami-qualification-dependencies;
        machineDaemon = true;
      };

      # The central machine executables (plan 122) for Linux hosts, from the
      # same frozen source and lock: the gateway the daemons connect to, the
      # admin command, and the Kikan distribution's worker, which composes
      # the machine pack and the Kikan-En authority and serves machine sites.
      # shikigami-machine-central builds the three in one Cabal build.
      packages.shikigami-machine-gateway = packExecutables [ "shikigami-machine-gateway" ];
      packages.shikigami-machine-admin = packExecutables [ "shikigami-machine-admin" ];
      packages.kikan-shikigami-worker = packExecutables [ "kikan-shikigami-worker" ];
      packages.shikigami-machine-central = packExecutables [ "shikigami-machine-gateway" "shikigami-machine-admin" "kikan-shikigami-worker" ];

      # A process image for a contained machine: call it with the tools the
      # machine's rules run, e.g.
      #   shikigami.legacyPackages.x86_64-linux.shikigamiProcessImage { tools = [ pkgs.bash pkgs.coreutils ]; }
      # Its image.json is the daemon's machines.daemon.processImage.
      legacyPackages.shikigamiProcessImage = { tools ? [ ] }: import ./nix/machine-image.nix {
        inherit pkgs lib tools;
        collector = "${config.packages.shikigami-machine}/bin/shikigami-workspace-collector";
      };

      # keiro-dsl output is generated bytes, and a formatter editing it is an
      # edit. Excluding it keeps two properties that both matter:
      #
      #   * The firewall. `-- @generated by keiro-dsl` files are overwritten on
      #     every scaffold and are never hand-modified; fourmolu is a hand.
      #   * Determinism. Scaffolding an unchanged specification twice must report
      #     every generated module `unchanged`. Formatting them makes the next
      #     scaffold report `overwritten` instead, and the committed bytes then
      #     alternate between generator output and formatter output forever.
      #
      # Only the generated paths are excluded. The create-once, hand-owned
      # KeiroConformance.Expectations module inside the conformance package is
      # deliberately NOT excluded: it is application code and is formatted like
      # any other.
      treefmt.settings.global.excludes = [
        "shikigami-core/data/shikigami.topology.json"
        "shikigami-core/src/Shikigami/Generated/*.hs"
        "shikigami-core/src/Shikigami/Generated/Nominals/*.hs"
        "shikigami-core/src/.keiro-dsl-generated-haskell-migrations/**"
        "shikigami-core/src/Shikigami/*/Generated/*.hs"
        "shikigami-core/src/keiro-dsl-conformance.workspace.*/*.cabal"
        "shikigami-core/src/keiro-dsl-conformance.workspace.*/src/Main.hs"
      ];
    };
}
