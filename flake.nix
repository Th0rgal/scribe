{
  description = "Scribe — Zero-GTK LeanUI.Kit + WPE DMA-BUF Markdown, LaTeX, and Voice Notes (Desktop + Android) with Hindsight sync";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    lean-ui = {
      url = "github:lfglabs-dev/lean-ui/f909a171c0d2fa1573f38e774de56041b32f34f6";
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
