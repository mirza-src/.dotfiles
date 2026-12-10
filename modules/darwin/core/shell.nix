# nix-darwin half of programs.shell (declared in ../common/shell.nix): the
# Nix zsh as the primary user's login shell. Apple's /bin/zsh ignores the
# TERMINFO_DIRS that set-environment exports after startup, so it can't find
# xterm-kitty or xterm-ghostty over ssh even though they're installed.
# Set with dscl rather than users.knownUsers, so nix-darwin doesn't take over
# the existing account.
{
  lib,
  config,
  ...
}:
let
  user = config.host.primaryUser;
  zsh = "/run/current-system/sw/bin/zsh";
in
{
  config = lib.mkIf config.programs.shell.enable {
    environment.shells = [ zsh ];

    system.activationScripts.postActivation.text = ''
      if [ "$(/usr/bin/dscl . -read /Users/${user} UserShell | /usr/bin/awk '{print $2}')" != "${zsh}" ]; then
        echo "setting ${user}'s login shell to ${zsh}..." >&2
        /usr/bin/dscl . -create /Users/${user} UserShell ${zsh}
      fi
    '';
  };
}
