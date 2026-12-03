# A process image for a contained machine (plan 121): the immutable root a
# machine's approved command rules run in, under systemd's RootDirectory.
#
# The root holds the Nix closure of `tools`, the deadline guard and busybox
# (for `env` and `sh`), with each tool's executables linked into /bin. A
# contained process has no network and writes only /workspace and /scratch,
# so `tools` must carry everything a rule needs, dependencies included (for
# example `ghc.withPackages`).
#
# The output's image.json is the daemon's `machines.daemon.processImage`
# value. A rule's argv[0] names a program by its path under `root`, for
# example "<out>/root/bin/cabal"; the daemon runs it as /bin/cabal inside.
{ pkgs, lib ? pkgs.lib, tools ? [ ], collector }:
let
  deadlineGuard = import ./workspace-deadline.nix { inherit pkgs; };
  busybox = pkgs.busybox;
  closure = pkgs.closureInfo { rootPaths = [ busybox deadlineGuard ] ++ tools; };
in
pkgs.runCommand "shikigami-process-image" { } ''
  root="$out/root"
  mkdir -p "$root"/bin "$root"/etc "$root"/proc "$root"/dev "$root"/tmp "$root"/workspace "$root"/scratch "$root"/nix/store
  while read -r path; do cp -a "$path" "$root/nix/store/"; done < ${closure}/store-paths
  ln -s ${busybox}/bin/busybox "$root/bin/env"
  ln -s ${busybox}/bin/busybox "$root/bin/sh"
  for tool in ${lib.concatStringsSep " " (map toString tools)}; do
    if [ -d "$tool/bin" ]; then
      for executable in "$tool"/bin/*; do ln -sfn "$executable" "$root/bin/$(basename "$executable")"; done
    fi
  done
  # The image's identity covers its whole closure and layout.
  identity=$( { cat ${closure}/store-paths; (cd "$root/bin" && for name in *; do printf '%s %s\n' "$name" "$(readlink "$name")"; done); } | sha256sum | cut -d ' ' -f1)
  printf '{"rootDirectory":"%s","rootIdentity":"sha256:%s","environmentExecutable":"/bin/env","deadlineExecutable":"%s","collectorExecutable":"%s"}\n' \
    "$root" "$identity" "${deadlineGuard}/bin/shikigami-workspace-deadline" "${collector}" > "$out/image.json"
''
