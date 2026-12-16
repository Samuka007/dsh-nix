# Nix-native DSH profile packager.
#
# A PLUGIN bundle is a plain (often non-flake) package directory: it carries
# its own package.json (with `dsh.bundle.patch`) and cordis.patch.yml.  We
# import it verbatim — we never transcribe its rows.
# A PROFILE bundle is the artifact we build: an immutable DSH profile
# directory (package.json manifest + node_modules view) that `dsh --profile`
# consumes.  Cordis stays DSH's runtime; this flake does not reimplement it.
#
#   nix flake check                         assertions + profile artifact shape
#   nix eval .#profiles.tui --json          the declared profile (ordered layers)
#   nix build .#packages.x86_64-linux.tui   the immutable profile directory
#   ./scripts/profile-smoke.sh              boot it with the packaged dsh CLI
#
# Optional: examples/profiles/dsh-web.nix shows importing dsh's own shipped
# bundles (non-flake repo input) with zero transcription; wire it in when a
# dsh checkout is visible to the flake.
{
  description = "Nix-native DSH profile packager";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  inputs.dsh = {
    url = "github:deepseek-ai/deepseek-harness/181d6850adc0aee018af2e4d66def7f42f23e3be";
    flake = false;
  };

  outputs = { self, nixpkgs, dsh }:
    let
      lib = nixpkgs.lib;
      systems = lib.intersectLists lib.systems.flakeExposed [
        "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin"
      ];
      forAllSystems = f: lib.genAttrs systems (system: f system);

      plugins = import ./lib/plugins.nix { inherit lib; };
      profilesLib = import ./lib/profiles.nix { inherit lib; };
      inBoxNames = [
        "@deepseek-ai/dsh-base"
        "@deepseek-ai/dsh-web-app"
        "@deepseek-ai/dsh-headless"
      ];
      tui = import ./examples/profiles/tui.nix {
        inherit plugins profilesLib inBoxNames;
      };
      tui-spec = import ./examples/profiles/tui-spec.nix {
        inherit profilesLib inBoxNames;
      };
      web = import ./examples/profiles/web.nix {
        inherit profilesLib inBoxNames;
      };
      headless = import ./examples/profiles/headless.nix {
        inherit profilesLib inBoxNames;
      };

      profiles = { inherit tui tui-spec web headless; };

      homeManagerModules.dsh = import ./modules/home-manager/dsh.nix {
        pluginsLib = plugins;
        inherit profilesLib inBoxNames;
        dshSrc = dsh;
      };

      # `pkgs.dsh` for any consumer applying the overlay.
      overlay = final: prev: {
        dsh = final.callPackage ./pkgs/dsh.nix { src = dsh; };
      };
    in
    {
      inherit lib plugins profilesLib profiles homeManagerModules;
      inherit overlay;

      overlays.default = overlay;

      # Convenience: importing this NixOS module wires the overlay into
      # nixpkgs, so `pkgs.dsh` resolves everywhere on the system.
      nixosModules.default = { config, lib, ... }: {
        nixpkgs.overlays = [ overlay ];
      };

      packages = forAllSystems (system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          dsh = pkgs.callPackage ./pkgs/dsh.nix { src = dsh; };

          tui = profilesLib.buildProfileBundle {
            inherit pkgs;
            profile = profiles.tui;
          };

          tui-spec = profilesLib.buildProfileBundle {
            inherit pkgs;
            profile = profiles.tui-spec;
          };

          web = profilesLib.buildProfileBundle {
            inherit pkgs;
            profile = profiles.web;
          };

          headless = profilesLib.buildProfileBundle {
            inherit pkgs;
            profile = profiles.headless;
          };
        });

      checks = forAllSystems (system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          dshPackage = self.packages.${system}.dsh;
          tuiArtifact = self.packages.${system}.tui;
          tuiSpecArtifact = self.packages.${system}.tui-spec;
          expectedLayers = builtins.toJSON [ "@dsh-nix/tui-core" ];
        in {
          cli = pkgs.runCommand "dsh-cli-check" { } ''
            export HOME="$TMPDIR/home"
            mkdir -p "$HOME"
            test "$(${dshPackage}/bin/dsh --version)" = "${dshPackage.version}"
            ${dshPackage}/bin/dsh acp --help > acp-help
            grep -q 'dsh --profile acp' acp-help
            touch "$out"
          '';

          profile-name =
            let
              profile = name: profilesLib.mkProfileBundle {
                inherit name;
                plugins = [ ];
              };
            in
            assert !(builtins.tryEval (profile "")).success;
            assert !(builtins.tryEval (profile null)).success;
            assert (profile "test").name == "test";
            pkgs.runCommand "dsh-profile-name-check" { } ''touch "$out"'';

          profile-tui = pkgs.runCommand "dsh-profile-tui-check" {
            nativeBuildInputs = [ pkgs.jq ];
          } ''
            package_json=${tuiArtifact}/package.json
            actual_layers=$(jq -c '.dsh.profile.bundles' "$package_json")
            expected_layers=${lib.escapeShellArg expectedLayers}
            test "$actual_layers" = "$expected_layers"

            test -L ${tuiArtifact}/node_modules/@dsh-nix/tui-core

            touch "$out"
          '';

          profile-tui-spec = pkgs.runCommand "dsh-profile-tui-spec-check" {
            nativeBuildInputs = [ pkgs.jq ];
          } ''
            package_json=${tuiSpecArtifact}/package.json
            actual_layers=$(jq -c '.dsh.profile.bundles' "$package_json")
            expected_layers=${lib.escapeShellArg expectedLayers}
            test "$actual_layers" = "$expected_layers"
            test -L ${tuiSpecArtifact}/node_modules/@dsh-nix/tui-core
            test -L ${tuiSpecArtifact}/node_modules/@dsh-nix

            touch "$out"
          '';

          home-module = pkgs.runCommand "dsh-home-module-check" {
            src = ./.;
            nativeBuildInputs = [ pkgs.nix ];
          } ''
            cd "$src"
            NIX_STATE_DIR="$TMPDIR/nix-state" \
              ${pkgs.nix}/bin/nix-instantiate --eval --strict --json \
              --arg pkgs 'import ${pkgs.path} {}' \
              tests/home-module.nix > "$TMPDIR/result.json"
            ${pkgs.jq}/bin/jq -e '.all == true' "$TMPDIR/result.json" > /dev/null
            touch "$out"
          '';

          # Boot each in-box profile and fail on inactive plugins, including
          # those that dsh's startup audit only warns about.
          profile-boot-web = pkgs.runCommand "dsh-profile-boot-web-check" {
            nativeBuildInputs = [ pkgs.nodejs ];
          } ''
            home="$TMPDIR/home"
            mkdir -p "$home/profiles"
            cp -a ${self.packages.${system}.web} "$home/profiles/web"
            chmod -R u+w "$home/profiles/web"
            ${pkgs.nodejs}/bin/node --expose-internals \
              ${./scripts/check-profile.mjs} \
              ${dshPackage} web "$home" --port 0 \
              > "$TMPDIR/check.log" 2>&1
            grep -q 'CHECK-OK' "$TMPDIR/check.log"
            touch "$out"
          '';

          profile-boot-headless = pkgs.runCommand "dsh-profile-boot-headless-check" {
            nativeBuildInputs = [ pkgs.nodejs ];
          } ''
            home="$TMPDIR/home"
            mkdir -p "$home/profiles"
            cp -a ${self.packages.${system}.headless} "$home/profiles/headless"
            chmod -R u+w "$home/profiles/headless"
            cp ${./tests/headless.patch.yml} "$home/cordis.patch.yml"
            cp ${./tests/headless-model.mjs} "$home/headless-model.mjs"

            check_headless() {
              timeout 30s ${pkgs.nodejs}/bin/node --expose-internals \
                ${./scripts/check-profile.mjs} \
                ${dshPackage} headless "$home" "$@"
            }
            check_headless check > "$TMPDIR/check.log"
            grep -Fxq 'headless task complete' "$TMPDIR/check.log"
            grep -Fxq 'CHECK-OK' "$TMPDIR/check.log"

            failure_log="$TMPDIR/failed.log"
            status=0
            check_headless --session-id missing check \
              > "$failure_log" 2>&1 || status=$?
            if [ "$status" -ne 1 ] || grep -Fxq 'CHECK-OK' "$failure_log"; then
              cat "$failure_log" >&2
              exit 1
            fi
            grep -q 'session "missing" does not exist' "$failure_log"
            touch "$out"
          '';

          # Counterexample: web-app without base must fail the boot check
          # with dsh's own fail-loud (pending services), proving the check
          # catches the composition error at build time.
          profile-boot-web-nobase = pkgs.runCommand "dsh-profile-boot-web-nobase-check" {
            nativeBuildInputs = [ pkgs.nodejs pkgs.jq ];
          } ''
            home="$TMPDIR/home"
            mkdir -p "$home/profiles"
            cp -a ${self.packages.${system}.web} "$home/profiles/web-nobase"
            chmod -R u+w "$home/profiles/web-nobase"
            jq '.dsh.profile.bundles = ["@deepseek-ai/dsh-web-app"]' \
              "$home/profiles/web-nobase/package.json" > "$TMPDIR/package.json"
            mv "$TMPDIR/package.json" "$home/profiles/web-nobase/package.json"
            if ${pkgs.nodejs}/bin/node --expose-internals \
              ${./scripts/check-profile.mjs} \
              ${dshPackage} web-nobase "$home" --port 0 \
              > "$TMPDIR/check.log" 2>&1; then
              echo "profile-boot-web-nobase: expected fail-loud, got success" >&2
              exit 1
            fi
            grep -q 'did not activate' "$TMPDIR/check.log"
            touch "$out"
          '';
        });

      devShells = forAllSystems (system:
        let pkgs = nixpkgs.legacyPackages.${system};
        in {
          default = pkgs.mkShell {
            packages = with pkgs; [ nodejs pnpm_11 yq-go ];
          };
        });
    };
}
