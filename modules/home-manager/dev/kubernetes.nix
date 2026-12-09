{
  lib,
  pkgs,
  config,
  ...
}:
let
  inherit (lib)
    literalExpression
    mkEnableOption
    mkIf
    mkOption
    types
    ;
  cfg = config.programs.kubernetes;
in
{
  options.programs.kubernetes = {
    enable = mkEnableOption "Kubernetes tools";

    helmPlugins = mkOption {
      type = types.listOf types.package;
      default = [ ];
      example = literalExpression "[ pkgs.kubernetes-helmPlugins.helm-diff ]";
      description = "Helm plugins to wrap the helm binary with.";
    };
  };

  config = mkIf cfg.enable {
    home.packages =
      with pkgs;
      [
        kubelogin
        kubelogin-oidc
        stern
        kubetail
        kubectl-tree
      ]
      ++ lib.optionals (cfg.helmPlugins != [ ]) [
        (wrapHelm kubernetes-helm { plugins = cfg.helmPlugins; })
      ];
    programs.kubecolor.enable = true;
    programs.kubecolor.enableZshIntegration = true;
  };
}
