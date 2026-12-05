{
  description = "swift-truss dev shell";
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
      in
      (
        let
          llvm22 = pkgs.llvmPackages_22.llvm;
          llvmPc =
            pkgs.runCommand "llvm-22-pc"
              {
                nativeBuildInputs = [ pkgs.haskellPackages.llvm-pkg-config ];
              }
              ''
                mkdir -p $out/lib/pkgconfig
                llvm-pkg-config --llvm-config=${llvm22.dev}/bin/llvm-config > $out/lib/pkgconfig/llvm.pc
              '';
          swiftToolchain = pkgs.symlinkJoin {
            name = "swift-toolchain";
            paths = [
              pkgs.swift
              pkgs.clang-tools
            ];
          };
        in
        {
          devShells.default = pkgs.mkShell {
            packages = with pkgs; [
              llvm22
              llvm22.dev
              llvmPackages_22.libllvm
              pkg-config
              llvmPc
              clang-tools
              clang
              swift
              swiftpm
              sourcekit-lsp
              swiftformat
            ];
            shellHook = ''
              export LLVM_CONFIG="${pkgs.llvmPackages_22.llvm}/bin/llvm-config"
              export SOURCEKIT_TOOLCHAIN_PATH="${swiftToolchain}"
            '';
          };
        }
      )
    );
}
