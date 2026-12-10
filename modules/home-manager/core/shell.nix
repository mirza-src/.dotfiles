# Shell setup, identical on Linux and macOS: zsh (oh-my-zsh, autosuggestions,
# syntax highlighting), fzf, direnv, tmux, neovim and starship. On NixOS the
# host's programs.shell makes zsh the login shell.
{
  lib,
  pkgs,
  config,
  ...
}:
let
  cfg = config.programs.shell;
in
{
  options.programs.shell.enable = lib.mkEnableOption "shell utilities and configuration";

  config = lib.mkIf cfg.enable {
    programs.zsh = {
      enable = true;
      enableCompletion = true;
      autosuggestion = {
        enable = true;
        strategy = [ "match_prev_cmd" ];
      };
      syntaxHighlighting.enable = true;
      enableVteIntegration = pkgs.stdenv.hostPlatform.isLinux;
      history = {
        size = 100000;
        save = 100000;
      };
      oh-my-zsh = {
        enable = true;
        plugins = [ "fzf" ];
      };
      # Remote hosts rarely ship kitty's terminfo; `kitten ssh` copies it over
      # (Ghostty does the same through its ssh-terminfo integration). A
      # function, not an alias, so zsh keeps ssh's own completion; piped or
      # scripted runs get plain ssh.
      initContent = ''
        ssh() {
          if [[ $TERM == xterm-kitty && -t 0 && -t 1 ]]; then
            kitten ssh "$@"
          else
            command ssh "$@"
          fi
        }
      '';
    };
    programs.dircolors.enable = true; # coloured ls

    programs.fzf.enable = true; # key bindings and fuzzy completion
    programs.direnv.enable = true;

    programs.tmux = {
      enable = true;
      baseIndex = 1;
      clock24 = true;
      keyMode = "vi";
      escapeTime = 600;
      customPaneNavigationAndResize = true;
      shell = "${pkgs.zsh}/bin/zsh";
      plugins = with pkgs.tmuxPlugins; [
        sensible
        vim-tmux-navigator
        catppuccin
        yank
        better-mouse-mode
      ];
    };

    programs.neovim = {
      enable = true;
      defaultEditor = true;
      viAlias = true;
      vimAlias = true;
      withNodeJs = true;
      withPython3 = true;
    };

    programs.starship = {
      enable = true;
      settings = fromTOML (builtins.readFile ./.config/starship.toml);
    };

    # Go's workspace (installed tools, module cache) out of sight instead of
    # ~/go. The go package itself comes from the host (programs.dev).
    programs.go = {
      enable = lib.mkDefault true;
      package = lib.mkDefault null;
      env.GOPATH = lib.mkDefault "${config.xdg.dataHome}/go";
    };
    home.sessionPath = [ "${config.xdg.dataHome}/go/bin" ];
  };
}
