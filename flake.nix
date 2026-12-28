{
  description = "leanbolt: Typed HTTP handlers and OpenAPI for Lean 4";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    treefmt-nix.url = "github:numtide/treefmt-nix";
    leankeel.url = "github:conao3/rust-leankeel";
    leankeel.inputs.nixpkgs.follows = "nixpkgs";
    leandantic = {
      url = "github:conao3/lean-leandantic/e91752a8d61ff27d2710c64cc3fae4eb7c6dc5ca";
      flake = false;
    };
  };

  outputs =
    inputs:
    inputs.flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [ inputs.treefmt-nix.flakeModule ];
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      perSystem =
        {
          pkgs,
          config,
          system,
          ...
        }:
        let
          manifest = builtins.fromJSON (builtins.readFile ./lake-manifest.json);
          dependency = pkgs.lib.findFirst (p: p.name == "leandantic") null manifest.packages;
          src = pkgs.lib.fileset.toSource {
            root = ./.;
            fileset = pkgs.lib.fileset.unions [
              ./lakefile.toml
              ./lean-toolchain
              ./Leanbolt.lean
              ./Leanbolt
              ./LeanboltTest.lean
              ./Demo
            ];
          };
        in
        {
          packages.default =
            assert dependency.rev == inputs.leandantic.rev;
            pkgs.stdenv.mkDerivation {
              pname = "leanbolt";
              inherit (builtins.fromTOML (builtins.readFile ./lakefile.toml)) version;
              inherit src;
              nativeBuildInputs = [ pkgs.lean4 ];
              buildPhase = ''
                runHook preBuild
                export HOME="$TMPDIR" LEAN_NUM_THREADS="$NIX_BUILD_CORES"
                cp -R ${inputs.leandantic} leandantic
                chmod -R u+w leandantic
                substituteInPlace lakefile.toml \
                  --replace-fail 'git = "${dependency.url}"' 'path = "leandantic"' \
                  --replace-fail 'rev = "${dependency.inputRev}"' ""
                lake build --wfail Leanbolt leanbolt-demo leanbolt-test
                lake test
                runHook postBuild
              '';
              installPhase = ''
                runHook preInstall
                install -Dm755 .lake/build/bin/leanbolt-demo "$out/bin/leanbolt-demo"
                runHook postInstall
              '';
              meta = {
                description = "Inventory API using leanbolt";
                license = pkgs.lib.licenses.asl20;
                mainProgram = "leanbolt-demo";
              };
            };

          treefmt = {
            projectRootFile = "flake.nix";
            programs.nixfmt.enable = true;
          };

          devShells.default = pkgs.mkShell {
            packages = [
              pkgs.lean4
              pkgs.gnumake
              pkgs.git
              (inputs.leankeel.packages.${system}.default.overrideAttrs { doCheck = false; })
              config.treefmt.build.wrapper
              (pkgs.python3.withPackages (p: [
                p.jsonschema
                p.openapi-spec-validator
              ]))
            ];
          };
        };
    };
}
