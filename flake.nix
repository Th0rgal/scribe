{
  description = "Scribe — Zero-GTK LeanUI.Kit + WPE DMA-BUF Markdown, LaTeX, and Voice Notes (Desktop + Android) with Hindsight sync";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    lean-ui = {
      url = "github:Th0rgal/lean-ui/a51a8b7bc635ab4f5a3a163dbc6cf30b7d50c7fa";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, lean-ui }:
    let
      systems = [ "aarch64-linux" "x86_64-linux" ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
    in
    {
      packages = forAllSystems (system:
        let
          pkgs = import nixpkgs { inherit system; };
          leanui-webview-host = lean-ui.packages.${system}.leanui-webview-host;
          scribe-desktop = pkgs.callPackage ./nix/package.nix {
            inherit lean-ui leanui-webview-host;
          };
        in
        {
          inherit scribe-desktop leanui-webview-host;
          scribe = scribe-desktop;
          scribe-locald = scribe-desktop.passthru.scribe-locald;
          default = scribe-desktop;
        }
      );

      overlays.default = final: _prev: {
        scribe-desktop = self.packages.${final.stdenv.hostPlatform.system}.scribe-desktop;
        scribe = final.scribe-desktop;
        scribe-locald = final.scribe-desktop.passthru.scribe-locald;
      };

      homeManagerModules.default = import ./nix/hm-module.nix;
    };
}
