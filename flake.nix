rec {
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    devenv = {
      url = "github:cachix/devenv";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    cachyos-kernel = {
      # Deliberately keeps its own nixpkgs, so its kernels hit cache.lantian.pub
      url = "github:xddxdd/nix-cachyos-kernel/release";
      inputs.flake-parts.follows = "devenv/flake-parts";
      inputs.flake-compat.follows = "devenv/flake-compat";
    };
    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.2.0";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.pre-commit.follows = "devenv/git-hooks";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    mangowm = {
      url = "github:mangowm/mango";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "devenv/flake-parts";
    };
    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-gaming = {
      url = "github:fufexan/nix-gaming";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "devenv/flake-parts";
      inputs.flake-compat.follows = "devenv/flake-compat";
      inputs.git-hooks.follows = "devenv/git-hooks";
    };
    # Steam config per game (compat tool, launch options), modules/_shared/steam-games.nix
    steam-config-nix = {
      url = "github:different-name/steam-config-nix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "devenv/flake-parts";
    };
    # Bleeding-edge XR packages (Monado from git), modules/nixos/gaming/vr
    nixpkgs-xr = {
      url = "github:nix-community/nixpkgs-xr";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    dank-material-shell = {
      url = "github:AvengeMedia/DankMaterialShell";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-compat.follows = "devenv/flake-compat";
    };
    dank-greeter = {
      url = "github:AvengeMedia/dank-greeter";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    danksearch = {
      url = "github:AvengeMedia/danksearch";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    dms-plugin-registry = {
      url = "github:AvengeMedia/dms-plugin-registry";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    cast-helper = {
      url = "github:Conava/cast-helper";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    gaze = {
      url = "github:GunduLabs/gaze";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    giantswarm = {
      url = "github:giantswarm/nix-gs";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Matt Pocock's agent skills (grill-me, to-spec, to-tickets, implement,
    # ...) for Claude Code and OpenCode (modules/home-manager/ai/local-ai.nix).
    mattpocock-skills = {
      url = "github:mattpocock/skills";
      flake = false;
    };

    # chronicle: turns AI-assisted tinkering into blog drafts (users/mirza).
    chronicle = {
      url = "github:mirza-src/chronicle";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # agentsync: bidirectional sync for Claude Code, Antigravity, and OpenCode
    # sessions, skills, and memories (users/mirza).
    agentsync = {
      url = "github:mirza-src/agentsync";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # openhid: phone-to-PC HID remote with Wayland virtual-input receiver.
    openhid = {
      url = "github:mirza-src/openhid";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # hearth: zero-cloud E2EE local-network video call and camera mirror server.
    hearth = {
      url = "github:mirza-src/hearth";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # hermes-smart-router: self-improving dynamic model router & /limits tracker for Hermes.
    hermes-smart-router = {
      url = "github:mirza-src/hermes-smart-router";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # agy-openai: OpenAI-compatible HTTP server backed by the Antigravity CLI (agy).
    agy-openai = {
      url = "github:mirza-src/agy-openai";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Hermes Agent: autonomous personal agent with persistent memory & skills.
    # Its locked nixpkgs currently also ships patchelf 0.15.2 while
    # nix/pm-packages.nix unconditionally patches patchelf 0.19.2; see the
    # workaround in overlays/hermes-agent.nix.
    hermes-agent = {
      url = "github:NousResearch/hermes-agent";
    };

    # HACK: To allow pure evaluation
    devenv-root = {
      url = "file+file:///dev/null";
      flake = false;
    };
  };

  nixConfig = {
    extra-substituters = [
      "https://mirza.cachix.org"
      "https://cache.lantian.pub/lantian"
      "https://nix-community.cachix.org"
      "https://cache.nixos-cuda.org"
      "https://cache.flox.dev"
      "https://devenv.cachix.org"
      "https://nix-gaming.cachix.org"
    ];
    extra-trusted-public-keys = [
      "mirza.cachix.org-1:vwtV8Hv7mWIiWlkhajOLA3KGpWVmjUwfKsj9L3bpjQU="
      "lantian:WVGO7vsRMSEN+h7Lp7kv6SAmrkEXgUGbbXm7jMDjBuQ="
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="
      "flox-cache-public-1:7F4OyH7ZCnFhcze3fJdfyXYLQw/aV7GEed86nQ7IsOs="
      "devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw="
      "nix-gaming.cachix.org-1:nbjlureqMbRAxR1gJ/f3hxemL9svXaZF/Ees8vCUUs4="
    ];
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
      nix-darwin,
      devenv,
      ...
    }@inputs:
    let
      inherit (nixpkgs) lib;

      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      forAllSystems = lib.genAttrs systems;

      # Only for building this flake's own packages (some are unfree); NixOS
      # and home-manager configure their own nixpkgs in modules.
      pkgsFor = forAllSystems (
        system:
        import nixpkgs {
          inherit system;
          config.allowUnfreePredicate = self.lib.allowUnfreePredicate;
        }
      );

      # One nixpkgs with all overlays and config, for home-manager (so modules
      # don't set nixpkgs.*, which would make home-manager import it again)
      # and the toolsets.
      userPkgsFor = forAllSystems (
        system:
        import nixpkgs {
          inherit system;
          overlays = lib.attrValues self.overlays;
          config = {
            inherit (self.lib) allowUnfreePredicate;
          };
        }
      );

      # packagesFromDirectoryRecursive includes functions like callPackage
      # Local packages, nested as in the directory tree
      localPackagesFor = forAllSystems (
        system:
        let
          pkgs = pkgsFor.${system};
        in
        lib.packagesFromDirectoryRecursive {
          inherit (pkgs) callPackage newScope;
          directory = ./pkgs;
        }
        // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          # Kernel modules from ./pkgs-kernel, under linuxPackages like in
          # nixpkgs. Built against the latest mainline kernel here; hosts
          # build them against their own kernel (see overlay.nix).
          linuxPackages = lib.packagesFromDirectoryRecursive {
            inherit (pkgs.linuxPackages_latest) callPackage;
            directory = ./pkgs-kernel;
          };
        }
      );
    in
    {
      # 'packages' must be flat: nested sets become e.g. giantswarm-gg
      packages = forAllSystems (system: self.lib.flattenPackages localPackagesFor.${system});

      legacyPackages = forAllSystems (
        system:
        localPackagesFor.${system}
        // {
          # Toolsets (./toolsets), switched on from anywhere with `tools`:
          # toolsets."<a>+<b>" is the combination of a and b.
          toolsets = self.lib.mkToolsets userPkgsFor.${system};
          toolsetInfo = self.lib.toolsetInfo userPkgsFor.${system};

          # Standalone home-manager configuration entrypoint
          # Available through 'home-manager switch --flake .#username'
          homeConfigurations = lib.genAttrs (self.lib.listNixModules ./users) (
            username:
            home-manager.lib.homeManagerConfiguration {
              pkgs = userPkgsFor.${system};
              extraSpecialArgs = {
                inherit self inputs username;
              };
              modules = [
                self.homeManagerModules.default
                ./users/${username}
              ];
            }
          );
        }
      );

      # `nix fmt`: nixfmt over the whole tree
      formatter = forAllSystems (system: pkgsFor.${system}.nixfmt-tree);

      # `nix flake check`: lint with statix and deadnix
      checks = forAllSystems (
        system:
        let
          pkgs = pkgsFor.${system};
        in
        {
          lint =
            pkgs.runCommand "lint"
              {
                nativeBuildInputs = [
                  pkgs.statix
                  pkgs.deadnix
                ];
              }
              ''
                cd ${self}
                statix check --config ${./statix.toml} .
                # Lambda args (overlay/callPackage signatures) are often unused on purpose.
                deadnix --fail --no-lambda-arg --exclude hosts/nixos/zephyrus/hardware-configuration.nix .
                touch $out
              '';
        }
      );

      devShells = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = devenv.lib.mkShell {
            inherit inputs pkgs;
            modules = [
              {
                # HACK: To allow pure evaluation
                devenv.root =
                  let
                    devenvRootFileContent = builtins.readFile inputs.devenv-root.outPath;
                  in
                  lib.mkIf (devenvRootFileContent != "") devenvRootFileContent;
              }
              {
                name = "dotfiles";

                # https://devenv.sh/reference/options/
                # packages = with pkgs; [ ];
              }
            ];
          };
        }
      );

      # NixOS configuration entrypoint
      # Available through 'nixos-rebuild switch --flake .#hostname'
      nixosConfigurations = nixpkgs.lib.genAttrs (self.lib.listNixModules ./hosts/nixos) (
        hostname:
        nixpkgs.lib.nixosSystem {
          specialArgs = {
            inherit
              self
              inputs
              hostname
              nixConfig
              ;
          };
          modules = [
            self.nixosModules.default
            ./hosts/nixos/${hostname}
          ];
        }
      );

      # nix-darwin configuration entrypoint
      # Available through 'darwin-rebuild switch --flake .#hostname'
      darwinConfigurations = nixpkgs.lib.genAttrs (self.lib.listNixModules ./hosts/darwin) (
        hostname:
        nix-darwin.lib.darwinSystem {
          specialArgs = {
            inherit
              self
              inputs
              hostname
              nixConfig
              ;
          };
          modules = [
            self.darwinModules.default
            ./hosts/darwin/${hostname}
          ];
        }
      );

      # deploy-rs: switch any machine, this one included, system and home.
      #   deploy .#legion              system, then home, on legion
      #   deploy .#macbook-pro.home    just home-manager on the Mac
      #   deploy .                     every machine
      #   deploy .#legion --boot       (or --test, --dry-activate) NixOS only
      #   deploy .#zephyrus.system --interactive-sudo true
      #                                first deploy, before sudo takes the agent key
      #                                (just .system: the flag would run home as root)
      # It connects over SSH as whoever runs it (this machine too: its own
      # MagicDNS name), sudoes for the system, and activates that user's home
      # (homeConfigurations.<user>) in whichever specialisation it's in now.
      # Each machine builds its own closure (remoteBuild: the Mac can't be
      # built from Linux; builds still go to legion via services.nix-share).
      deploy.nodes =
        let
          # deploy-rs' activators with nixpkgs' (cached) deploy-rs binary, as
          # its README suggests.
          activate =
            system:
            (import nixpkgs {
              inherit system;
              overlays = [
                inputs.deploy-rs.overlays.default
                (final: prev: {
                  deploy-rs = {
                    inherit (nixpkgs.legacyPackages.${system}) deploy-rs;
                    inherit (prev.deploy-rs) lib;
                  };
                })
              ];
            }).deploy-rs.lib.activate;

          # Every user's home in one profile; the activation picks the one of
          # the user deploying, and stays in the specialisation that user's
          # home is in (each writes its name to ~/.local/share/home-manager/
          # profile, see users/mirza). Switch specialisations with
          # `nh home switch -s <name>` on the machine.
          homes =
            system:
            (activate system).custom
              (nixpkgs.legacyPackages.${system}.linkFarm "homes" (
                lib.mapAttrs (_: hm: hm.activationPackage) self.legacyPackages.${system}.homeConfigurations
              ))
              ''
                home=$PROFILE/$(id -un)
                if [ ! -e "$home/activate" ]; then
                  echo "deploy: no homeConfigurations.$(id -un) in this flake" >&2
                  exit 1
                fi
                spec=$(cat "''${XDG_DATA_HOME:-$HOME/.local/share}/home-manager/profile" 2>/dev/null || true)
                if [ -n "$spec" ] && [ -x "$home/specialisation/$spec/activate" ]; then
                  exec "$home/specialisation/$spec/activate"
                fi
                exec "$home/activate"
              '';

          node =
            kind: host: cfg:
            let
              inherit (cfg.pkgs.stdenv.hostPlatform) system;
            in
            {
              hostname = host; # MagicDNS
              # No sshUser/user: the `deploy` wrapper (users/mirza) passes whoever runs
              # it as --ssh-user, which the home profile also activates as.
              # NixOS sudo accepts the forwarded agent key (nixos/defaults.nix).
              sshOpts = [ "-A" ];
              remoteBuild = true;
              # On macOS the activation never sees the confirmation (it waits
              # for /tmp/<canary> to go, FSEvents reports /private/tmp/...), so
              # it times out and rolls back a confirmed deploy.
              magicRollback = kind != "darwin";
              profilesOrder = [
                "system"
                "home"
              ];
              profiles = {
                system = {
                  user = "root";
                  path = (activate system).${kind} cfg;
                  # nix-darwin has no such PAM module, so the Mac still asks.
                  # Only here: deploy-rs puts sudo in front of every profile
                  # with interactiveSudo, so home would activate as root.
                  interactiveSudo = kind == "darwin";
                };
                home.path = homes system;
              };
            };
        in
        lib.mapAttrs (node "nixos") self.nixosConfigurations
        // lib.mapAttrs (node "darwin") self.darwinConfigurations;

      overlays.default = (import ./overlay.nix) inputs;

      lib = import ./lib {
        inherit self;
        inherit (nixpkgs) lib;
      };

      modules = import ./modules {
        inherit self;
        inherit (nixpkgs) lib;
      };
      nixosModules = self.modules.nixos;
      darwinModules = self.modules.darwin;
      homeManagerModules = self.modules.home-manager;

      templates =
        nixpkgs.lib.genAttrs (self.lib.listNixModules ./templates) (template: {
          path = ./templates/${template};
          description = "Template for ${template}";
        })
        // {
          default = self.templates.devenv;
        };
    };
}
