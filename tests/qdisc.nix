{ pkgs }:
let
  lib = pkgs.lib;
  inherit (import ./lib.nix { inherit pkgs; }) commandsRejected failedAssertions qdiscCommandsOf vethConfig;

  # expected commands of the first and second qdisc in a chain on a:v0
  root = args: "qdisc add dev v0 root handle 1: ${args}";
  child = args: "qdisc add dev v0 parent 1:1 handle 2: ${args}";

  tbf = { rateMbit = 100000; burstBytes = 1514; limitBytes = 100000000; };
  tbfArgs = "tbf rate 100000Mbit burst 1514 limit 100000000";
  shaperThenEmulator = {
    shaper = { inherit tbf; };
    emulator = { parent = "shaper"; netem.delayMs = 10; };
  };
  singleChainMessage = "nixnet: a:v0: qdiscs must form a single chain, a root without parent and every other the only child of an existing qdisc";
in
lib.runTests {
  testSingleQdiscIsRoot = {
    expr = qdiscCommandsOf { veth.qdiscs.emulator.netem.delayMs = 10; };
    expected = [ (root "netem delay 10ms") ];
  };
  testNoQdiscs = {
    expr = qdiscCommandsOf { };
    expected = [ ];
  };
  testChainFollowsParents = {
    expr = qdiscCommandsOf { veth.qdiscs = shaperThenEmulator; };
    expected = [ (root tbfArgs) (child "netem delay 10ms") ];
  };
  testReversedChain = {
    expr = qdiscCommandsOf {
      veth.qdiscs = {
        emulator.netem.delayMs = 10;
        shaper = {
          parent = "emulator";
          tbf = { rateMbit = 0.5; burstBytes = 1600; latencyMs = 50; extraArgs = [ "peakrate" "1mbit" "mtu" "1514" ]; };
        };
      };
    };
    expected = [
      (root "netem delay 10ms")
      (child "tbf rate 0.5Mbit burst 1600 latency 50ms peakrate 1mbit mtu 1514")
    ];
  };
  testSameKindTwice = {
    expr = qdiscCommandsOf {
      veth.qdiscs = {
        delay.netem.delayMs = 10;
        loss = { parent = "delay"; netem.loss.random.percent = 1; };
      };
    };
    expected = [ (root "netem delay 10ms") (child "netem loss random 1%") ];
  };

  # interface entries merge field by field with the veth entry of the same name
  testIfaceInheritsFields = {
    expr = qdiscCommandsOf {
      veth.qdiscs = shaperThenEmulator;
      ifaceA.qdiscs.emulator.netem.loss.random.percent = 1;
    };
    expected = [ (root tbfArgs) (child "netem delay 10ms loss random 1%") ];
  };
  testIfaceAddsQdisc = {
    expr = qdiscCommandsOf {
      veth.qdiscs.shaper = { inherit tbf; };
      ifaceA.qdiscs.emulator = { parent = "shaper"; netem.delayMs = 20; };
    };
    expected = [ (root tbfArgs) (child "netem delay 20ms") ];
  };
  testIfaceOtherKindReplacesQdisc = {
    expr = qdiscCommandsOf {
      veth.qdiscs = shaperThenEmulator;
      ifaceA.qdiscs.shaper.netem.delayMs = 5;
    };
    expected = [ (root "netem delay 5ms") (child "netem delay 10ms") ];
  };
  testIfaceNullRemovesQdisc = {
    expr = qdiscCommandsOf {
      veth.qdiscs = shaperThenEmulator;
      ifaceA.qdiscs = { shaper = null; emulator.parent = "root"; };
    };
    expected = [ (root "netem delay 10ms") ];
  };

  testRemovedNetemOption = {
    expr = failedAssertions (vethConfig { veth.netem.delayMs = 10; });
    expected = [ "nixnet: `veths.v0.netem` has been replaced by `qdiscs.<name>.netem`" ];
  };
  testTwoRootsRejected = {
    expr = failedAssertions (vethConfig { ifaceA.qdiscs = { shaper = { inherit tbf; }; emulator.netem.delayMs = 10; }; });
    expected = [ singleChainMessage ];
  };
  testMissingParentRejected = {
    expr = failedAssertions (vethConfig { ifaceA.qdiscs.emulator = { parent = "shaper"; netem.delayMs = 10; }; });
    expected = [ singleChainMessage ];
  };
  testTwoKindsRejected = {
    expr = failedAssertions (vethConfig { ifaceA.qdiscs.both = { inherit tbf; netem.delayMs = 10; }; });
    expected = [ "nixnet: a:v0 qdiscs.both: set exactly one of netem, tbf" ];
  };
  testDummyInterfaceQdiscsRejected = {
    expr = failedAssertions {
      imports = [ (vethConfig { }) ];
      nodes.b.networking.interfaces.d0.qdiscs.emulator.netem.delayMs = 10;
    };
    expected = [ "nixnet: `nodes.b.networking.interfaces.d0.qdiscs` is set, but only veth endpoints have qdiscs" ];
  };
  testRootNameRejected = {
    expr = failedAssertions (vethConfig { ifaceA.qdiscs.root.netem.delayMs = 10; });
    expected = [ "nixnet: a:v0: `root` is reserved as parent of the root qdisc, not a qdisc name" ];
  };

  testTbfLimitAndLatencyRejected = {
    expr = failedAssertions (vethConfig { ifaceA.qdiscs.shaper.tbf = tbf // { latencyMs = 50; }; });
    expected = [ "nixnet: tbf on a:v0 qdiscs.shaper: set exactly one of limitBytes and latencyMs" ];
  };
  testTbfWithoutRateRejected = {
    expr = failedAssertions (vethConfig { ifaceA.qdiscs.shaper.tbf = { burstBytes = 1514; limitBytes = 1000; }; });
    expected = [ "nixnet: tbf on a:v0 qdiscs.shaper: rateMbit and burstBytes are required" ];
  };
  testTbfBurstBelowFrameRejected = {
    expr = failedAssertions (vethConfig { ifaceA = { mtu = 9000; qdiscs.shaper = { inherit tbf; }; }; });
    expected = [ "nixnet: tbf on a:v0 qdiscs.shaper: burstBytes must hold the largest frame of 9014 bytes, larger non-GSO packets are dropped" ];
  };
  testTbfZeroRateRejected = {
    expr = commandsRejected { veth.qdiscs.shaper.tbf = tbf // { rateMbit = 0; }; };
    expected = true;
  };
}
