{
  description = "Capsa: isolated application exports for NixOS Restic jobs";
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }: {
    nixosModules.default = ./module.nix;
    checks.x86_64-linux =
      let
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
      in
      {
        formatting = pkgs.runCommand "capsa-formatting" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
          find ${./.} -name "*.nix" -type f -exec nixfmt --check {} +
          touch "$out"
        '';
        capture =
          pkgs.runCommand "capsa-capture-test"
            {
              nativeBuildInputs = with pkgs; [
                restic
                sqlite
                rsync
              ];
            }
            ''
              bash ${./tests/capture.sh} ${./capture.sh}
              touch "$out"
            '';
        integration = pkgs.testers.runNixOSTest (import ./tests/integration.nix);
      };
  };
}
