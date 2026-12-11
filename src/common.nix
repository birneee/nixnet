# General-purpose helpers shared across the src/ modules and flake.nix.
{ pkgs }:
let
  lib = pkgs.lib;
  # Pick the first non-null element from a priority-ordered list.
  firstNonNull = lib.findFirst (x: x != null) null;
  mkNullableOption =
    type: description:
    lib.mkOption {
      type = lib.types.nullOr type;
      default = null;
      inherit description;
    };
  # Pick the first non-null value for `field` from a priority-ordered list of attrsets (nulls skipped).
  resolveFirst =
    field: sources:
    firstNonNull (map (src: if src == null then null else src.${field} or null) sources);
  # Hidden option keeping a removed one definable, so removedOptionAssertion can report it.
  mkRemovedOption = lib.mkOption {
    visible = false;
    default = null;
    type = lib.types.nullOr lib.types.anything;
  };
  # Assertion failing when the removed option at `path` is set.
  removedOptionAssertion = path: value: message: {
    assertion = value == null;
    message = "nixnet: `${path}` ${message}";
  };
in
{
  # Join non-empty strings with newlines.
  concatNonEmpty = strs: lib.concatStringsSep "\n" (lib.filter (s: s != "") strs);

  # Emit `_PATH="<pkg>/bin:$_PATH"` lines for prepending packages to PATH.
  mkPathLines = pkgs: lib.concatMapStringsSep "\n" (pkg: ''_PATH="${pkg}/bin:$_PATH"'') pkgs;

  # Just the busybox applets actually needed anywhere in nixnet (sysctl, jail's
  # sed, write_run_json's grep/awk/find/xargs/sed), not all ~400 of them (which
  # would risk shadowing same-named tools elsewhere, e.g. busybox's own
  # `ping`/`mount`/`kill`/`init`).
  busyboxMini = pkgs.linkFarm "busybox-mini" (
    map (n: {
      name = "bin/${n}";
      path = "${pkgs.busybox}/bin/${n}";
    }) [ "sed" "sysctl" "grep" "awk" "find" "xargs" ]
  );

  # Attrs type that still type-checks the legacy list form, so `apply` can throw a
  # migration error instead of a type error. `either` hides sub-options from the
  # option docs, so restore them from the attrs type.
  attrsOrLegacyList =
    attrsType:
    lib.types.either (lib.types.listOf lib.types.anything) attrsType
    // {
      inherit (attrsType) getSubOptions;
    };

  inherit mkNullableOption;
  mkNullableBoolOption = mkNullableOption lib.types.bool;
  mkNullableIntOption = mkNullableOption lib.types.ints.unsigned;

  # A rate in Mbit as tc takes it, fractions kept.
  formatMbit = rateMbit: "${builtins.toJSON rateMbit}Mbit";

  # Apply f to the tag name and value of a `lib.types.attrTag` value.
  mapAttrTag = f: tagged: lib.head (lib.mapAttrsToList f tagged);

  # Shape shared by the cascading (interface > veth > top-level) option modules,
  # link_options.nix and ethtool_options.nix: `fieldNames` for testbed_options.nix
  # to resolve, `cascadeType` for the veth-level and top-level options, and `type`
  # for the interface-level one, which additionally takes an `extraArgs` escape
  # hatch (no sensible override-vs-merge default across 3 levels).
  mkCascade =
    { options, extraArgsDescription }:
    {
      fieldNames = lib.attrNames options;
      cascadeType = lib.types.submodule { inherit options; };
      type = lib.types.submodule {
        options = options // {
          extraArgs = mkNullableOption (lib.types.listOf lib.types.str) extraArgsDescription;
        };
      };
    };

  inherit resolveFirst mkRemovedOption removedOptionAssertion;

  # Merge a priority-ordered list of attrsets (nulls skipped) field by field, with the
  # fields of the first one; null if all are null.
  resolveFields =
    sources:
    let
      present = lib.remove null sources;
    in
    if present == [ ] then
      null
    else
      builtins.mapAttrs (field: _: resolveFirst field present) (lib.head present);

  # Module that declares a removed top-level option and adds its assertion.
  mkRemovedOptionModule =
    name: message:
    { config, ... }:
    {
      options.${name} = mkRemovedOption;
      config.assertions = [ (removedOptionAssertion name config.${name} message) ];
    };
}
