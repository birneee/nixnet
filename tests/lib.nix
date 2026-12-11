# Helpers shared by the eval tests. Not a test itself: exports functions only,
# so the test runner discovers no derivations here.
{ pkgs }:
let
  lib = pkgs.lib;

  evalUnchecked =
    networkConfig:
    lib.evalModules {
      modules = [
        (import ../src/testbed_options.nix {
          inherit pkgs;
          nixpkgs = pkgs.path;
        })
        networkConfig
      ];
    };
  failedAssertionsOf =
    result: map (a: a.message) (lib.filter (a: !a.assertion) result.config.assertions);
in
rec {
  # Messages of the unmet assertions of a testbed config.
  failedAssertions = networkConfig: failedAssertionsOf (evalUnchecked networkConfig);

  # Evaluate a testbed config, throwing the messages of any unmet assertion.
  evalConfig =
    networkConfig:
    let
      result = evalUnchecked networkConfig;
      failed = failedAssertionsOf result;
    in
    if failed != [ ] then throw (lib.concatStringsSep "\n" failed) else result;

  # A veth v0 between nodes a and b, with veth-level and a-side interface-level settings.
  vethConfig =
    { veth ? { }, ifaceA ? { } }:
    {
      nodes.a.networking.interfaces.v0 = ifaceA;
      nodes.b = { };
      veths.v0 = veth // {
        a.node = "a";
        b.node = "b";
      };
    };

  # `tc qdisc` commands of endpoint a:v0 of a vethConfig.
  qdiscCommandsOf =
    settings:
    let
      config = (evalConfig (vethConfig settings)).config;
    in
    (import ../src/qdisc_options.nix { inherit pkgs; }).mkCommands { node = "a"; iface = "v0"; }
      config.veths.v0
      config.nodes.a.networking.interfaces.v0;

  # Whether evaluating the `tc qdisc` commands of a vethConfig fails, e.g. on a type error.
  commandsRejected = settings: !(builtins.tryEval (builtins.deepSeq (qdiscCommandsOf settings) true)).success;

  # Interface settings with a single /24 IPv4 address.
  ipv4Iface = address: { ipv4.addresses = [ { inherit address; prefixLength = 24; } ]; };

  # The setup/run script generated for a config.
  mkScript =
    networkConfig:
    (import ../src/testbed_script.nix {
      inherit pkgs;
      config = (evalConfig networkConfig).config;
    }).scriptText;
}
