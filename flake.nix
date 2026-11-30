{
  description = "systemd-cri Go rewrite";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    pre-commit-hooks.url = "github:cachix/pre-commit-hooks.nix";
    gomod2nix.url = "github:nix-community/gomod2nix";
  };

  outputs = { self, nixpkgs, flake-utils, pre-commit-hooks, gomod2nix, ... }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs {
          inherit system;
          overlays = [ gomod2nix.overlays.default ];
        };
        go = pkgs.go_1_26;
        preCommit = pre-commit-hooks.lib.${system}.run {
          src = ./.;
          hooks = {
            gofmt.enable = true;
          };
        };
        app = pkgs.buildGoApplication {
          inherit go;
          pname = "systemd-cri";
          version = "0.2.0";
          src = ./.;
          modules = ./gomod2nix.toml;
          subPackages = [ "cmd/systemd-cri" ];
          GOTOOLCHAIN = "local";
        };

        # Dedicated offline checks
        lintCheck = app.overrideAttrs (old: {
          pname = "systemd-cri-lint";
          nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ pkgs.golangci-lint ];
          buildPhase = ''
            export GOCACHE=$TMPDIR/go-cache
            export GOPATH=$TMPDIR/go
            export GOLANGCI_LINT_CACHE=$TMPDIR/golangci-lint-cache
            golangci-lint run ./...
          '';
          installPhase = "touch $out";
          doCheck = false;
        });

        govetCheck = app.overrideAttrs (old: {
          pname = "systemd-cri-govet";
          buildPhase = ''
            export GOCACHE=$TMPDIR/go-cache
            export GOPATH=$TMPDIR/go
            go vet ./...
          '';
          installPhase = "touch $out";
          doCheck = false;
        });
        integrationTest = import ./tests/integration.nix { inherit pkgs app; };
        version = if (self ? shortRev) then self.shortRev else "dev";

        # Build a release tarball for a given target
        mkReleaseTarball = name: appBuild: pkgs.stdenv.mkDerivation {
          pname = "systemd-cri-release-${name}";
          inherit version;
          src = appBuild;

          nativeBuildInputs = [ pkgs.gnutar pkgs.gzip ];

          buildPhase = ''
            mkdir -p systemd-cri/bin
            find $src -type f -name systemd-cri -exec cp {} systemd-cri/bin/ \;
            cp ${./README.md} systemd-cri/ 2>/dev/null || echo "No README" > systemd-cri/README.md
            cp ${./LICENSE} systemd-cri/ 2>/dev/null || true
          '';

          installPhase = ''
            mkdir -p $out
            tar -czvf $out/systemd-cri-${name}.tar.gz systemd-cri
          '';
        };

        app-x86_64 = app;
        app-aarch64 = app.overrideAttrs (old: {
          GOARCH = "arm64";
          CGO_ENABLED = "0";
        });

        releaseTarball-x86_64 = mkReleaseTarball "x86_64-linux" app-x86_64;
        releaseTarball-aarch64 = mkReleaseTarball "aarch64-linux" app-aarch64;
      in
      {
        packages = {
          default = app;
          systemd-cri = app;
          inherit releaseTarball-x86_64 releaseTarball-aarch64;

          # Build release artifacts + checksums (writes to ./release/)
          release = pkgs.writeShellScriptBin "systemd-cri-release" ''
            set -e
            rm -rf release
            mkdir -p release

            echo "Building release tarballs..."
            cp ${releaseTarball-x86_64}/*.tar.gz release/
            cp ${releaseTarball-aarch64}/*.tar.gz release/

            cd release
            sha256sum *.tar.gz > SHA256SUMS
            echo ""
            echo "Release artifacts:"
            ls -lh
            echo ""
            cat SHA256SUMS
          '';
        };

        devShells.default = pkgs.mkShell {
          packages = [
            go
            pkgs.gopls
            pkgs.gotools
            pkgs.golangci-lint
            pkgs.pre-commit
            pkgs.gomod2nix
            pkgs.cri-tools
          ];
          GO111MODULE = "on";
          GOTOOLCHAIN = "local";
          shellHook = preCommit.shellHook;
        };

        checks = {
          pre-commit = preCommit;
          gobuild = app;
          lint = lintCheck;
          govet = govetCheck;
          gotest = app.overrideAttrs (_: {
            doCheck = true;
          });
          integration = integrationTest;
        };
      });
}
