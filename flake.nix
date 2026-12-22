{
  description = "leanbolt development shell";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/1e69be93f90631933f1b6cb823bc985c152d2575";

  outputs =
    { nixpkgs, ... }:
    {
      devShells = nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ] (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = pkgs.mkShell {
            packages = [
              pkgs.lean4
              pkgs.git
              (pkgs.python3.withPackages (p: [
                p.jsonschema
                p.openapi-spec-validator
              ]))
            ];
          };
        }
      );
    };
}
