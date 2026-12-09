# Sane defaults for Obsidian when enabled (extends upstream programs.obsidian).
{
  lib,
  pkgs,
  config,
  ...
}:
{
  config = lib.mkIf config.programs.obsidian.enable {
    programs.obsidian.defaultSettings = {
      corePlugins = lib.mkDefault [
        "audio-recorder"
        "backlink"
        "bookmarks"
        "canvas"
        "command-palette"
        "daily-notes"
        "editor-status"
        "file-explorer"
        "file-recovery"
        "global-search"
        "graph"
        "markdown-importer"
        "note-composer"
        "outgoing-link"
        "outline"
        "page-preview"
        "properties"
        "random-note"
        "slash-command"
        "slides"
        "switcher"
        "tag-pane"
        "templates"
        "word-count"
        "workspaces"
        "zk-prefixer"
      ];
      communityPlugins = lib.mkDefault (
        with pkgs.obsidian-plugins;
        [
          github-embeds
          shiki
        ]
      );
    };

    # Obsidian's config dir has to exist before the vault module writes to it.
    home.activation.createObsidianDir = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      run mkdir -p "${
        if pkgs.stdenv.hostPlatform.isDarwin then
          "${config.home.homeDirectory}/Library/Application Support"
        else
          config.xdg.configHome
      }/obsidian"
    '';
  };
}
