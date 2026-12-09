# Sunshine game streaming (started on demand).
{
  pkgs,
  ...
}:
{
  services.sunshine = {
    enable = true;
    autoStart = false;
    capSysAdmin = true;
    openFirewall = true;
    settings = {
      # The 13700KF has no iGPU: encode on the RTX 4080.
      encoder = "nvenc";
    };
    applications = {
      apps = [
        {
          name = "Steam";
          detached = [
            "${pkgs.util-linux}/bin/setsid ${pkgs.steam}/bin/steam steam://open/bigpicture"
          ];
          prep-cmd = [
            # {
            #   do = "mmsg dispatch create_virtual_output,HEADLESS-1";
            #   undo = "mmsg dispatch destroy_virtual_output,HEADLESS-1";
            # }
            # {
            #   do = "wlr-randr --output HEADLESS-1 --custom-mode \${SUNSHINE_CLIENT_WIDTH}x\${SUNSHINE_CLIENT_HEIGHT}@\${SUNSHINE_CLIENT_FPS}Hz";
            # }
          ];
        }
      ];
    };
  };
}
