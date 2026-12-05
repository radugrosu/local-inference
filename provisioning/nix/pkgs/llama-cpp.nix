# llama.cpp pinned independently of nixpkgs: engines move faster than the package set, and new
# models need new releases (Qwen4 needs >= v1.1.1; nixpkgs-unstable has 1.1.0 on 2026-12-05).
# To bump: set version + hash (nix flake prefetch tarball+https://github.com/ggml-org/llama.cpp/
# archive/refs/tags/v<version>.tar.gz), set npmDepsHash = lib.fakeHash, build, copy the reported hash.
{ lib, llama-cpp, fetchFromGitHub }:
let
  version = "1.1.1";
in
llama-cpp.overrideAttrs (final: prev: {
  inherit version;
  src = fetchFromGitHub {
    owner = "ggml-org";
    repo = "llama.cpp";
    tag = "v${version}";
    hash = "sha256-TbaztJwADE4M3BsdAQ/tz44UuzHWDRU6uWZWInzjgLw=";
  };
  npmDepsHash = "sha256-ogXf1Ay3TnCLbkMcXVHdZhxL3PzJdlMT+RyXpcy/Qrw=";
  # nixpkgs hard-codes the build number/commit of its own release (informational only).
  cmakeFlags = map (f: builtins.replaceStrings [ "=12774" "=1715275" ] [ "=0" "=v${version}" ] f) prev.cmakeFlags;
})
