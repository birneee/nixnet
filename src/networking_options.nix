{
  pkgs,
  nixpkgs,
}:
let
  lib = pkgs.lib;
  utils = import "${nixpkgs}/nixos/lib/utils.nix" {
    inherit lib pkgs;
    config = { };
  };
  nixosOpts =
    (lib.evalModules {
      modules = [
        "${nixpkgs}/nixos/modules/tasks/network-interfaces.nix"
        { _module.check = false; }
      ];
      specialArgs = { inherit utils pkgs; };
    }).options;
  inherit (import ./common.nix { inherit pkgs; }) mkRemovedOption;
  qdiscModule = import ./qdisc_options.nix { inherit pkgs; };
in
lib.types.submodule {
  options = {
    defaultGateway =
      let
        nixosDefaultGateway = nixosOpts.networking.defaultGateway;
      in
      lib.mkOption {
        inherit (nixosDefaultGateway) default description;
        type = lib.types.nullOr (
          lib.types.submodule {
            options = {
              inherit (nixosDefaultGateway.type.getSubOptions [ ])
                address
                interface
                metric
                source
                ;
            };
          }
        );
      };
    defaultGateway6 =
      let
        nixosDefaultGateway6 = nixosOpts.networking.defaultGateway6;
      in
      lib.mkOption {
        inherit (nixosDefaultGateway6) default description;
        type = lib.types.nullOr (
          lib.types.submodule {
            options = {
              inherit (nixosDefaultGateway6.type.getSubOptions [ ])
                address
                interface
                metric
                source
                ;
            };
          }
        );
      };
    interfaces =
      let
        nixosInterfaces = nixosOpts.networking.interfaces;
      in
      lib.mkOption {
        default = { };
        inherit (nixosInterfaces) description;
        type = lib.types.attrsOf (
          lib.types.submodule {
            options = {
              ipv4 =
                let
                  nixosIpv4 = (nixosInterfaces.type.getSubOptions [ ]).ipv4;
                in
                {
                  addresses = lib.mkOption {
                    default = [ ];
                    inherit (nixosIpv4.addresses) description;
                    type = lib.types.listOf (
                      lib.types.submodule {
                        options = {
                          inherit (nixosIpv4.addresses.type.nestedTypes.elemType.getSubOptions [ ]) address prefixLength;
                        };
                      }
                    );
                  };
                  routes = lib.mkOption {
                    default = [ ];
                    inherit (nixosIpv4.routes) description;
                    type = lib.types.listOf (
                      lib.types.submodule {
                        options = {
                          inherit (nixosIpv4.routes.type.nestedTypes.elemType.getSubOptions [ ])
                            address
                            prefixLength
                            via
                            type
                            options
                            ;
                        };
                      }
                    );
                  };
                };
              ipv6 =
                let
                  nixosIpv6 = (nixosInterfaces.type.getSubOptions [ ]).ipv6;
                in
                {
                  addresses = lib.mkOption {
                    default = [ ];
                    inherit (nixosIpv6.addresses) description;
                    type = lib.types.listOf (
                      lib.types.submodule {
                        options = {
                          inherit (nixosIpv6.addresses.type.nestedTypes.elemType.getSubOptions [ ]) address prefixLength;
                        };
                      }
                    );
                  };
                  routes = lib.mkOption {
                    default = [ ];
                    inherit (nixosIpv6.routes) description;
                    type = lib.types.listOf (
                      lib.types.submodule {
                        options = {
                          inherit (nixosIpv6.routes.type.nestedTypes.elemType.getSubOptions [ ])
                            address
                            prefixLength
                            via
                            type
                            options
                            ;
                        };
                      }
                    );
                  };
                };
              mtu =
                let
                  nixosMtu = (nixosInterfaces.type.getSubOptions [ ]).mtu;
                in
                lib.mkOption {
                  inherit (nixosMtu) type default example;
                  description =
                    nixosMtu.description
                    + " Same type as NixOS networking.interfaces.<name>.mtu. Overrides veth-level and top-level mtu.";
                };
              macAddress =
                let
                  nixosMacAddress = (nixosInterfaces.type.getSubOptions [ ]).macAddress;
                in
                lib.mkOption {
                  inherit (nixosMacAddress) type default example;
                  description =
                    nixosMacAddress.description
                    + " Same type as NixOS networking.interfaces.<name>.macAddress. Known at nix-eval time, so arpPrefill uses it directly instead of reading it back at runtime. Takes precedence over deterministicMacAddress.";
                };
              deterministicMacAddress = lib.mkOption {
                type = lib.types.nullOr lib.types.bool;
                default = null;
                description = "Compute this interface's MAC address deterministically during nix evaluation instead of leaving it to the kernel at runtime. Overrides veth-level and top-level deterministicMacAddress. Ignored if macAddress is set explicitly.";
              };
              netem = mkRemovedOption;
              qdiscs = lib.mkOption {
                type = qdiscModule.type;
                default = { };
                description = ''
                  Qdiscs by name, chained via parent, merged over the veth-level qdisc of the same name:
                  fields of the same kind are inherited, another kind replaces it, null removes it.
                '';
              };
              arp = lib.mkOption {
                type = lib.types.nullOr lib.types.bool;
                default = null;
                description = "Enable ARP on this interface. Overrides veth-level and top-level arp.";
              };
              arpPrefill = lib.mkOption {
                type = lib.types.nullOr lib.types.bool;
                default = null;
                description = "Prefill ARP table with the peer's MAC address. Overrides veth-level and top-level arpPrefill.";
              };
              link = lib.mkOption {
                type = (import ./link_options.nix { inherit pkgs; }).type;
                default = { };
                description = "Direct mappings of `ip link set` flags (see ip-link(8)) for this interface. Each field overrides veth-level and top-level link settings individually.";
              };
              ethtool = lib.mkOption {
                type = (import ./ethtool_options.nix { inherit pkgs; }).type;
                default = { };
                description = "Direct mappings of `ethtool` settings (see ethtool(8)) for this interface. Each field overrides veth-level and top-level ethtool settings individually.";
              };
            };
          }
        );
      };
  };
}
