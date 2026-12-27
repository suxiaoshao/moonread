{
  description = "Moonread development environment";

  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.xz";
    rust-overlay = {
      url = "git+https://github.com/oxalica/rust-overlay?shallow=1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    { nixpkgs, rust-overlay, ... }:
    let
      forAllSystems = nixpkgs.lib.genAttrs [
        "aarch64-darwin"
        "x86_64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      pkgsFor =
        system:
        import nixpkgs {
          inherit system;
          overlays = [ rust-overlay.overlays.default ];
        };
    in
    {
      devShells = forAllSystems (
        system:
        let
          pkgs = pkgsFor system;
          # Remove the override when the channel includes Swift 6.4.4.
          swiftFormat =
            if pkgs.lib.versionOlder pkgs.swift-format.version "6.4.4" then
              pkgs.swift-format.override {
                swift_release = "6.4.4";
                swift_sources.swift-format = {
                  hash = "sha256-TKF21lOHp1ZzKVmVR38Pc15SIw0G/eGcXvV6oWopK0E=";
                  swiftpmDeps.hash = "sha256-p4YCMFzNL43AE36YJyRVwrx6z06HCUH0BRQ4dJsneic=";
                };
              }
            else
              pkgs.swift-format;
          rust =
            (pkgs.rust-bin.stable.latest.minimal.override {
              extensions = [
                "clippy"
                "rustfmt"
              ];
              targets = pkgs.lib.optionals pkgs.stdenv.hostPlatform.isDarwin [
                "aarch64-apple-ios"
                "aarch64-apple-ios-sim"
              ];
            }).overrideAttrs
              (
                _:
                pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
                  # rust-overlay otherwise propagates Nix's macOS compiler and
                  # target libraries even when the shell uses stdenvNoCC.
                  depsHostHostPropagated = [ ];
                  propagatedBuildInputs = [ ];
                  depsTargetTargetPropagated = [ ];
                }
              );
          # Xcode owns the Apple SDK and linker. Do not shadow them with
          # Nix's macOS-only SDK or compiler wrappers in the iOS environment.
          mkShell = if pkgs.stdenv.hostPlatform.isDarwin then pkgs.mkShellNoCC else pkgs.mkShell;
          checks = [
            rust
            pkgs.nixfmt
            pkgs.actionlint
            pkgs.gitleaks
            pkgs.zola
          ];
        in
        {
          default = mkShell { packages = checks ++ [ swiftFormat ]; };
          # Non-Swift jobs should not compile the formatter on a cold runner.
          checks = mkShell { packages = checks; };
        }
      );

      formatter = forAllSystems (system: (pkgsFor system).nixfmt);
    };
}
