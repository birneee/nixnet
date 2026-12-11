{ pkgs }:
let
  lib = pkgs.lib;
  inherit (import ./lib.nix { inherit pkgs; }) commandsRejected failedAssertions qdiscCommandsOf vethConfig;

  # Veth-level and a-side interface-level netem of qdisc `emu`.
  netemSettings =
    { veth ? null, ifaceA ? null }:
    {
      veth.qdiscs = lib.optionalAttrs (veth != null) { emu.netem = veth; };
      ifaceA.qdiscs = lib.optionalAttrs (ifaceA != null) { emu.netem = ifaceA; };
    };

  # tc-netem(8) arguments on a:v0
  argsOf = netem: lib.removePrefix "qdisc add dev v0 root handle 1: netem " (lib.head (qdiscCommandsOf (netemSettings netem)));
  failedAssertionsOf = netem: failedAssertions (vethConfig (netemSettings netem));
  isRejected = netem: commandsRejected (netemSettings netem);
in
lib.runTests {
  testRandom = {
    expr = argsOf { veth.loss.random.percent = 1; };
    expected = "loss random 1%";
  };
  testRandomCorrelation = {
    expr = argsOf { veth.loss.random = { percent = 0.3; correlation = 25; }; };
    expected = "loss random 0.3% 25%";
  };
  # unset parameters are omitted, tc fills in its defaults
  testStateOnlySetParameters = {
    expr = argsOf { veth.loss.state = { p13 = 5; p31 = 50; p32 = 30; }; };
    expected = "loss state 5% 50% 30%";
  };
  testStateAllParameters = {
    expr = argsOf { veth.loss.state = { p13 = 5; p31 = 50; p32 = 30; p23 = 90; p14 = 1; }; };
    expected = "loss state 5% 50% 30% 90% 1%";
  };
  testGemodelOnlySetParameters = {
    expr = argsOf { veth.loss.gemodel.p = 1; };
    expected = "loss gemodel 1%";
  };
  testEcn = {
    expr = argsOf { veth = { delayMs = 10; loss.random.percent = 1; ecn = true; rateMbit = 100; }; };
    expected = "delay 10ms loss random 1% ecn rate 100Mbit";
  };
  testFractionalRate = {
    expr = argsOf { veth.rateMbit = 0.5; };
    expected = "rate 0.5Mbit";
  };
  # BDP 6.5Mbit/s * 20ms = 16250 bytes, 10.8 packets of the default mtu 1500, plus 5
  testFractionalRateExtraLimit = {
    expr = argsOf { veth = { delayMs = 20; rateMbit = 6.5; extraLimitPackets = 5; }; };
    expected = "delay 20ms rate 6.5Mbit limit 15";
  };
  testLimitPackets = {
    expr = argsOf { veth.limitPackets = 1000; };
    expected = "limit 1000";
  };
  testLimitAndExtraLimitRejected = {
    expr = failedAssertionsOf { ifaceA = { delayMs = 20; rateMbit = 1; limitPackets = 10; extraLimitPackets = 0; }; };
    expected = [ "nixnet: netem on a:v0 qdiscs.emu: set either limitPackets or extraLimitPackets" ];
  };
  testExtraLimitWithoutDelayRejected = {
    expr = failedAssertionsOf { ifaceA = { rateMbit = 100; extraLimitPackets = 0; }; };
    expected = [ "nixnet: netem on a:v0 qdiscs.emu: extraLimitPackets requires delayMs and rateMbit" ];
  };
  testRemovedOptions = {
    expr = failedAssertionsOf { ifaceA = { limit = 10; autoLimit = true; lossPercent = 1; }; };
    expected = [
      "nixnet: `a:v0 qdiscs.emu.netem.autoLimit` has been replaced by `extraLimitPackets`, 0 for the same limit"
      "nixnet: `a:v0 qdiscs.emu.netem.limit` has been renamed to `limitPackets`"
      "nixnet: `a:v0 qdiscs.emu.netem.lossPercent` has been removed, use `loss.random.percent`"
    ];
  };

  # interface loss replaces the veth loss as a whole, other fields cascade individually
  testIfaceLossReplacesLinkLoss = {
    expr = argsOf {
      veth = { delayMs = 10; loss.random.percent = 1; };
      ifaceA.loss.gemodel.p = 2;
    };
    expected = "delay 10ms loss gemodel 2%";
  };
  testIfaceEcnWithLinkLoss = {
    expr = argsOf { veth.loss.random.percent = 1; ifaceA.ecn = true; };
    expected = "loss random 1% ecn";
  };

  testExtraArgsAppended = {
    expr = argsOf { veth.delayMs = 10; ifaceA.extraArgs = [ "duplicate" "1%" ]; };
    expected = "delay 10ms duplicate 1%";
  };
  testIfaceExtraArgsReplaceLinkExtraArgs = {
    expr = argsOf { veth.extraArgs = [ "duplicate" "1%" ]; ifaceA.extraArgs = [ "reorder" "1%" ]; };
    expected = "reorder 1%";
  };

  # sums of exactly 100 are valid as long as the rounded u32 values do not overflow
  testValidConfigPassesAssertions = {
    expr = failedAssertionsOf { veth.loss.state = { p13 = 5; p31 = 40; p32 = 60; p23 = 100; p14 = 95; }; };
    expected = [ ];
  };
  testStateLeavingState1Overflows = {
    expr = failedAssertionsOf { veth.loss.state = { p13 = 60; p31 = 40; p32 = 0; p23 = 100; p14 = 50; }; };
    expected = [
      "nixnet: netem on a:v0 qdiscs.emu: loss.state: p13 + p14 must not exceed 100, both leave state 1 (summed after rounding, so e.g. 50 + 50 overflows too)"
      "nixnet: netem on b:v0 qdiscs.emu: loss.state: p13 + p14 must not exceed 100, both leave state 1 (summed after rounding, so e.g. 50 + 50 overflows too)"
    ];
  };
  # both halves of UINT32_MAX round up, wrapping the kernel's sum to 0
  testStateRoundingOverflows = {
    expr = failedAssertionsOf { ifaceA.loss.state = { p13 = 50; p31 = 50; p32 = 0; p23 = 100; p14 = 50; }; };
    expected = [
      "nixnet: netem on a:v0 qdiscs.emu: loss.state: p13 + p14 must not exceed 100, both leave state 1 (summed after rounding, so e.g. 50 + 50 overflows too)"
    ];
  };
  testStateLeavingState3Overflows = {
    expr = failedAssertionsOf { ifaceA.loss.state = { p13 = 5; p31 = 95; p32 = 10; }; };
    expected = [
      "nixnet: netem on a:v0 qdiscs.emu: loss.state: p31 + p32 must not exceed 100, both leave state 3 (summed after rounding, so e.g. 50 + 50 overflows too)"
    ];
  };
  # a gap would shift p32 into p31's position
  testStateGapRejected = {
    expr = failedAssertionsOf { ifaceA.loss.state = { p13 = 5; p32 = 30; }; };
    expected = [ "nixnet: netem on a:v0 qdiscs.emu: loss.state: `p32` requires `p31`, tc's parameters are positional" ];
  };
  testGemodelGapRejected = {
    expr = failedAssertionsOf { ifaceA.loss.gemodel = { p = 1; oneMinusH = 70; }; };
    expected = [ "nixnet: netem on a:v0 qdiscs.emu: loss.gemodel: `oneMinusH` requires `r`, tc's parameters are positional" ];
  };

  testRejectsTwoModels = {
    expr = isRejected { veth.loss = { random.percent = 1; gemodel.p = 1; }; };
    expected = true;
  };
  testRejectsEmptyLoss = {
    expr = isRejected { veth.loss = { }; };
    expected = true;
  };
  testRejectsForeignParameter = {
    expr = isRejected { veth.loss.random = { percent = 1; p13 = 5; }; };
    expected = true;
  };
  # tc's argument is 1-H, a bare h would be ambiguous
  testRejectsAmbiguousH = {
    expr = isRejected { veth.loss.gemodel = { p = 1; h = 70; }; };
    expected = true;
  };
  testRejectsMissingRequiredParameter = {
    expr = isRejected { veth.loss.state.p31 = 5; };
    expected = true;
  };
  testRejectsPercentAbove100 = {
    expr = isRejected { veth.loss.random.percent = 101; };
    expected = true;
  };
  testRejectsNegativePercent = {
    expr = isRejected { veth.loss.gemodel.p = -1; };
    expected = true;
  };
}
