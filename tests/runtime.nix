{ pkgs, ... }:
let
  lib = pkgs.lib;

  jail_pkg = pkgs.callPackage ../jail/pkgs/jail.nix { };

  inherit (import ./lib.nix { inherit pkgs; }) evalConfig ipv4Iface;

  mkExperiment =
    networkConfig:
    import ../src/testbed_jail.nix {
      inherit pkgs jail_pkg;
      config = (evalConfig networkConfig).config;
    };

  # Builds a test script that runs the testbed and asserts its exit code.
  mkExitCodeTest =
    name: networkConfig: expected:
    let
      testbed = mkExperiment { imports = [ networkConfig ]; workDir = null; };
    in
    pkgs.writeShellApplication {
      name = "test-nixnet-${name}";
      runtimeInputs = [ pkgs.coreutils ];
      text = ''
        _rc=0
        ${lib.getExe testbed} || _rc=$?
        [ "$_rc" -eq ${toString expected} ] || {
          echo "expected exit ${toString expected}, got $_rc"
          exit 1
        }
      '';
    };

  # Sends UDP GSO buffers whose segments all start with the buffer id; the receiver
  # checks whether some buffer arrived partially, i.e. lost single segments.
  # A repeated hello, answered once the receiver is bound, starts the sending.
  gsoProbe = pkgs.writeText "gso_probe.py" ''
    import collections, socket, sys, time
    UDP_SEGMENT, SEGMENT, SEGMENTS, BUFFERS, HELLO = 103, 1200, 8, 200, b"hello"
    mode, addr = sys.argv[1], (sys.argv[2], 5000)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    if mode == "send":
        sock.settimeout(0.1)
        for _ in range(100):
            sock.sendto(HELLO, addr)
            try:
                sock.recv(len(HELLO))
                break
            except (TimeoutError, ConnectionRefusedError):
                pass
        else:
            sys.exit(f"{addr[0]}: no receiver")
        sock.setsockopt(socket.SOL_UDP, UDP_SEGMENT, SEGMENT)
        for buffer_id in range(BUFFERS):
            sock.sendto(buffer_id.to_bytes(4, "big").ljust(SEGMENT, b"x") * SEGMENTS, addr)
            time.sleep(0.001)  # below queue limits, so only netem drops
        sys.exit()
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 1 << 24)
    sock.bind(addr)
    sock.settimeout(30)  # until the sender's hello
    received = collections.Counter()
    try:
        while True:
            data, sender = sock.recvfrom(65536)
            if data == HELLO:
                sock.sendto(HELLO, sender)
                sock.settimeout(1)
            else:
                received[int.from_bytes(data[:4], "big")] += 1
    except TimeoutError:
        pass
    partial = sum(0 < n < SEGMENTS for n in received.values())
    print(f"{addr[0]}: {len(received)} buffers received, {partial} partially")
    sys.exit(0 if received and (partial > 0) == (mode == "expect-partial") else 1)
  '';
in
{
  # Awaited script exits non-zero → testbed exits 1
  test-nixnet-awaited-script-fails = mkExitCodeTest "awaited-script-fails" {
    name = "testbed";
    nodes.n.scripts.fail = {
      exec = "exit 1";
      await = true;
    };
  } 1;

  # Foreground script exits non-zero → testbed exits 1
  test-nixnet-foreground-script-fails = mkExitCodeTest "foreground-script-fails" {
    name = "testbed";
    nodes.n.scripts.fail = {
      exec = "exit 1";
      foreground = true;
    };
  } 1;

  # Non-awaited background script exits non-zero → testbed exits 1
  # The sentinel gives fail script enough time to exit before.
  test-nixnet-background-script-fails = mkExitCodeTest "background-script-fails" {
    name = "testbed";
    nodes.n.scripts = {
      fail.exec = "exit 1";
      sentinel = { exec = "sleep 1"; await = true; };
    };
  } 1;

  # Awaited script exits 0 → testbed exits 0
  test-nixnet-awaited-script-succeeds = mkExitCodeTest "awaited-script-succeeds" {
    name = "testbed";
    nodes.n.scripts.ok = {
      exec = "exit 0";
      await = true;
    };
  } 0;

  # tc and the kernel accept every loss model and report back exactly the configured parameters
  test-nixnet-netem-loss-models = mkExitCodeTest "netem-loss-models" {
    name = "testbed";
    nodes.a.scripts.check = {
      exec = ''
        tc qdisc show
        tc qdisc show dev r | grep -F "loss 1% 25% duplicate 1%" &&
          tc qdisc show dev s | grep -F "loss state p13 5% p31 50% p32 10% p23 100% p14 0%" &&
          tc qdisc show dev g | grep -F "loss gemodel p 1% r 10% 1-h 70% 1-k 0.5%" | grep -F ecn
      '';
      await = true;
    };
    # interface-level extraArgs combine with the veth-level loss
    nodes.a.networking.interfaces.r.qdiscs.emulator.netem.extraArgs = [ "duplicate" "1%" ];
    nodes.b = { };
    veths = lib.mapAttrs (_: netem: { qdiscs.emulator = { inherit netem; }; a.node = "a"; b.node = "b"; }) {
      r.loss.random = { percent = 1; correlation = 25; };
      # p23 and p14 unset, tc fills in its defaults
      s.loss.state = { p13 = 5; p31 = 50; p32 = 10; };
      g = {
        loss.gemodel = { p = 1; r = 10; oneMinusH = 70; oneMinusK = 0.5; };
        ecn = true;
      };
    };
  } 0;

  # tbf splits GSO packets before its child netem drops, a root netem drops a GSO packet whole
  test-nixnet-qdisc-chain-splits-gso = mkExitCodeTest "qdisc-chain-splits-gso" {
    name = "testbed";
    nodes.a = {
      packages = [ pkgs.python3 ];
      networking.interfaces = {
        split = ipv4Iface "10.0.0.1";
        whole = ipv4Iface "10.0.1.1";
      };
      scripts.send.exec = "python3 ${gsoProbe} send 10.0.0.2 & python3 ${gsoProbe} send 10.0.1.2; wait";
    };
    nodes.b = {
      packages = [ pkgs.python3 ];
      networking.interfaces = {
        split = ipv4Iface "10.0.0.2";
        whole = ipv4Iface "10.0.1.2";
      };
      scripts.check = {
        exec = ''
          python3 ${gsoProbe} expect-partial 10.0.0.2 &
          python3 ${gsoProbe} expect-whole 10.0.1.2 && wait $! &&
            tc qdisc show dev split | grep -F "qdisc netem 2: parent 1:1"
        '';
        await = true;
      };
    };
    veths = lib.mapAttrs (_: qdiscs: { inherit qdiscs; a.node = "a"; b.node = "b"; }) {
      split = {
        shaper.tbf = { rateMbit = 100000; burstBytes = 1514; limitBytes = 100000000; };
        emulator = { parent = "shaper"; netem.loss.random.percent = 30; };
      };
      whole.emulator.netem.loss.random.percent = 30;
    };
  } 0;
}
