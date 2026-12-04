# Reads the inventory and model registry (TOML, owned by the stack, not by Nix) into one attrset.
# Same shape as `python3 tools/check_inventory.py --dump-json`.
{ lib, sources }:
let
  readToml = path: builtins.fromTOML (builtins.readFile path);

  tomlFilesIn =
    dir:
    lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix ".toml" name) (
      builtins.readDir dir
    );

  readRegistry =
    dir:
    lib.mapAttrs' (
      name: _: lib.nameValuePair (lib.removeSuffix ".toml" name) (readToml (dir + "/${name}"))
    ) (tomlFilesIn dir);
in
{
  nodes = (readToml (sources.inventory + "/nodes.toml")).nodes;
  teams = (readToml (sources.inventory + "/teams.toml")).teams;
  profiles = (readToml (sources.inventory + "/profiles.toml")).profiles;
  models = readRegistry sources.modelRegistry;
}
