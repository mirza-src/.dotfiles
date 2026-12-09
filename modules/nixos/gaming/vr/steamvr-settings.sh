# steamvr-settings-apply: merges programs.vr.steamvrSettings ($settings_patch,
# prepended by the module) into SteamVR's steamvr.vrsettings. Only the keys
# given are set; everything else SteamVR or the user put there stays.
# Idempotent; run by programs.vr.userJobs (boot, rebuilds, SteamVR changes).

if steamvr_running; then
	echo "SteamVR is running and would write its own settings over these when it exits:"
	echo "close it, then run steamvr-settings-apply again."
	exit 0
fi

if ! settings=$(steamvr_settings_file); then
	echo "Steam hasn't run for this user yet: nothing to do."
	exit 0
fi
json_update "$settings" '. * $patch[0]' --slurpfile patch "$settings_patch"
