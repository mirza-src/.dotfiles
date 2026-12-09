# NixOS half of programs.workstation: Firefox, ungoogled-chromium (for sites
# needing Chromium), desktop utilities, and default MIME associations.
{
  lib,
  pkgs,
  config,
  ...
}:
let
  cfg = config.programs.workstation;
  browser = "firefox.desktop";
  files = "org.kde.dolphin.desktop";
  archive = "org.kde.ark.desktop";
  media = "vlc.desktop";
  editor = "dev.zed.Zed.desktop";
in
{
  config = lib.mkIf cfg.enable {
    programs.firefox.enable = true;

    environment.systemPackages = with pkgs; [
      ungoogled-chromium
      kdePackages.dolphin
      kdePackages.ark
      kdePackages.filelight
      gcr_4
      adwaita-icon-theme
    ];

    xdg.mime.defaultApplications = {
      "text/html" = browser;
      "x-scheme-handler/http" = browser;
      "x-scheme-handler/https" = browser;
      "x-scheme-handler/about" = browser;
      "x-scheme-handler/unknown" = browser;
      "application/xhtml+xml" = browser;
      "application/pdf" = browser;

      "inode/directory" = files;

      "application/zip" = archive;
      "application/x-tar" = archive;
      "application/gzip" = archive;
      "application/x-bzip2" = archive;
      "application/x-xz" = archive;
      "application/x-7z-compressed" = archive;
      "application/vnd.rar" = archive;

      "video/mp4" = media;
      "video/x-matroska" = media;
      "video/webm" = media;
      "video/quicktime" = media;
      "audio/mpeg" = media;
      "audio/flac" = media;
      "audio/ogg" = media;
      "audio/mp4" = media;

      "text/plain" = editor;
      "application/json" = editor;
      "text/markdown" = editor;
    };
  };
}
