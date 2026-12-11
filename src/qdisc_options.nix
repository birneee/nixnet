{ pkgs }:
let
  lib = pkgs.lib;
  inherit (import ./common.nix { inherit pkgs; })
    mapAttrTag
    mkNullableOption
    resolveFields
    resolveFirst
    ;
  # Each exposes type, description, labels, and assertions and mkArgs taking a context (see contextOf).
  qdiscModules = {
    netem = import ./netem_options.nix { inherit pkgs; };
    tbf = import ./tbf_options.nix { inherit pkgs; };
  };
  kinds = lib.attrNames qdiscModules;
  kindsOf = entry: lib.filter (kind: entry.${kind} != null) kinds;
  mapQdisc = f: entry: mapAttrTag (kind: cfg: f kind qdiscModules.${kind} cfg) entry.qdisc;

  # Merge the entries of one name, highest priority first: fields of the same kind are
  # inherited, an entry of another kind replaces the lower ones.
  mergeEntries =
    name: sources:
    let
      present = lib.remove null sources;
      entryKinds = lib.findFirst (ks: ks != [ ]) [ ] (map kindsOf present);
      parent = resolveFirst "parent" present;
    in
    {
      inherit name;
      parent = if parent == "root" then null else parent;
      qdisc = lib.genAttrs entryKinds (kind: resolveFields (map (entry: entry.${kind}) present));
    };

  # Qdiscs of one veth endpoint by name, interface-level entries merged over veth-level ones.
  resolveQdiscs =
    veth: iface:
    let
      ifaceQdiscs = iface.qdiscs or { };
    in
    lib.mapAttrs (
      name: _:
      mergeEntries name [
        (ifaceQdiscs.${name} or null)
        (veth.qdiscs.${name} or null)
      ]
    ) (lib.filterAttrs (_: entry: entry != null) (veth.qdiscs // ifaceQdiscs));

  # Qdiscs from `parent` down, following each one's first child.
  chainFrom =
    qdiscs: parent:
    let
      children = lib.filter (q: q.parent == parent) (lib.attrValues qdiscs);
      child = lib.head children;
    in
    lib.optionals (children != [ ]) ([ child ] ++ chainFrom qdiscs child.name);

  resolveChain = veth: iface: chainFrom (resolveQdiscs veth iface) null;

  whereOf = endpoint: "${endpoint.node}:${endpoint.iface}";
  # What a qdisc kind's assertions and mkArgs know about the qdisc beyond its config.
  contextOf = endpoint: iface: q: {
    where = "${whereOf endpoint} qdiscs.${q.name}";
    mtu = if iface.mtu != null then iface.mtu else defaultMtu;
  };
  # the kernel's default for veths
  defaultMtu = 1500;
in
{
  type = lib.types.attrsOf (
    lib.types.nullOr (
      lib.types.submodule {
        options = {
          parent = mkNullableOption lib.types.str ''
            Name of the parent qdisc, of which this is the only child. Unset or "root" for the
            root qdisc, "root" also overriding an inherited parent.
          '';
        } // lib.mapAttrs (_: m: mkNullableOption m.type "${m.description} Exactly one kind per qdisc.") qdiscModules;
      }
    )
  );

  # Assertions of the qdiscs on veth `endpoint`, whose interface config is `iface`.
  assertions =
    endpoint: veth: iface:
    let
      qdiscs = resolveQdiscs veth iface;
      where = whereOf endpoint;
    in
    [
      {
        assertion = !(qdiscs ? root);
        message = "nixnet: ${where}: `root` is reserved as parent of the root qdisc, not a qdisc name";
      }
      {
        assertion = lib.length (chainFrom qdiscs null) == lib.length (lib.attrNames qdiscs);
        message = "nixnet: ${where}: qdiscs must form a single chain, a root without parent and every other the only child of an existing qdisc";
      }
    ]
    ++ lib.concatMap (
      q:
      let
        context = contextOf endpoint iface q;
      in
      [
        {
          assertion = lib.length (lib.attrNames q.qdisc) == 1;
          message = "nixnet: ${context.where}: set exactly one of ${lib.concatStringsSep ", " kinds}";
        }
      ]
      ++ lib.concatLists (lib.mapAttrsToList (kind: qdiscModules.${kind}.assertions context) q.qdisc)
    ) (lib.attrValues qdiscs);

  labels = veth: iface: lib.concatMap (mapQdisc (_: m: m.labels)) (resolveChain veth iface);

  # `tc qdisc` arguments of the chain on veth `endpoint`, handles counting up from 1:
  mkCommands =
    endpoint: veth: iface:
    lib.imap1 (
      i: q:
      let
        parent = if i == 1 then "root" else "parent ${toString (i - 1)}:1";
      in
      mapQdisc (
        kind: m: cfg:
        "qdisc add dev ${endpoint.iface} ${parent} handle ${toString i}: ${kind} ${m.mkArgs (contextOf endpoint iface q) cfg}"
      ) q
    ) (resolveChain veth iface);
}
