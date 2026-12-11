{ pkgs }:
let
  lib = pkgs.lib;
  inherit (import ./common.nix { inherit pkgs; }) formatMbit mkNullableOption;
in
{
  description = "Token bucket filter qdisc, see tc-tbf(8).";
  labels = t: [ "tbf ${formatMbit t.rateMbit}/s" ];

  # tc-tbf(8) parameters, nullable so that an interface-level qdisc can set only some
  type = lib.types.submodule {
    options = {
      rateMbit = mkNullableOption lib.types.numbers.positive "Token rate in Mbit/s (`rate`), fractions allowed (e.g. 0.5). Required.";
      burstBytes = mkNullableOption lib.types.ints.positive ''
        Bucket size in bytes (`burst`), as rounded by tc also the largest packet tbf passes on:
        larger GSO packets are split into their segments, other larger packets are dropped.
        At least the largest frame (the interface's mtu + 14), smaller than a GSO packet
        to split it. Required.
      '';
      limitBytes = mkNullableOption lib.types.ints.positive "Queue size in bytes (`limit`). Exactly one of limitBytes and latencyMs.";
      latencyMs = mkNullableOption lib.types.numbers.positive "Maximum time a packet may wait in the queue (`latency`). Exactly one of limitBytes and latencyMs.";
      extraArgs =
        mkNullableOption (lib.types.listOf lib.types.str) "Extra arguments appended verbatim to the `tc qdisc ... tbf` invocation, for tc-tbf(8) parameters not otherwise modeled."
        // {
          example = [ "peakrate" "1gbit" "mtu" "1514" ];
        };
    };
  };

  assertions =
    { where, mtu }:
    t:
    let
      largestFrame = mtu + 14;
    in
    [
      {
        assertion = t.rateMbit != null && t.burstBytes != null;
        message = "nixnet: tbf on ${where}: rateMbit and burstBytes are required";
      }
      {
        assertion = t.burstBytes == null || t.burstBytes >= largestFrame;
        message = "nixnet: tbf on ${where}: burstBytes must hold the largest frame of ${toString largestFrame} bytes, larger non-GSO packets are dropped";
      }
      {
        assertion = (t.limitBytes == null) != (t.latencyMs == null);
        message = "nixnet: tbf on ${where}: set exactly one of limitBytes and latencyMs";
      }
    ];

  mkArgs =
    _context: t:
    lib.concatStringsSep " " (
      [
        "rate ${formatMbit t.rateMbit}"
        "burst ${toString t.burstBytes}"
      ]
      ++ lib.optional (t.limitBytes != null) "limit ${toString t.limitBytes}"
      ++ lib.optional (t.latencyMs != null) "latency ${builtins.toJSON t.latencyMs}ms"
      ++ lib.optionals (t.extraArgs != null) t.extraArgs
    );
}
