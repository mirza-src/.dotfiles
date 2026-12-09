# Shared by the VR helper scripts (prepended to each): where Steam, its
# libraries, SteamVR and SteamVR's registration and settings files are.

# Steam's own folder (the default library). NixOS' Steam uses
# ~/.local/share/Steam; ~/.steam/steam links there.
steam_root() {
	local d
	for d in "${STEAM_ROOT:-}" "$HOME/.local/share/Steam" "$HOME/.steam/steam"; do
		if [ -n "$d" ] && [ -d "$d/steamapps" ]; then
			realpath "$d"
			return 0
		fi
	done
	return 1
}

# Every Steam library folder, the default one first.
steam_libraries() {
	local root
	root=$(steam_root) || return 1
	{
		echo "$root"
		if [ -f "$root/steamapps/libraryfolders.vdf" ]; then
			sed -n 's/^[[:space:]]*"path"[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' "$root/steamapps/libraryfolders.vdf"
		fi
	} | while IFS= read -r lib; do
		[ -d "$lib/steamapps" ] && realpath "$lib"
	done | awk '!seen[$0]++'
}

# The install folder of the Steam app in steamapps/common/<$1>, in any library.
steam_app_dir() {
	local lib
	while IFS= read -r lib; do
		if [ -d "$lib/steamapps/common/$1" ]; then
			echo "$lib/steamapps/common/$1"
			return 0
		fi
	done < <(steam_libraries)
	return 1
}

# SteamVR's registration file: which drivers it loads, which OpenVR runtime
# games get, where its config and logs go.
vrpath_file() {
	echo "${VR_PATHREG_OVERRIDE:-${XDG_CONFIG_HOME:-$HOME/.config}/openvr/openvrpaths.vrpath}"
}

steamvr_running() {
	pgrep -x vrserver >/dev/null || pgrep -x vrmonitor >/dev/null || pgrep -x vrcompositor >/dev/null
}

# Runs jq filter $2 (further jq arguments after it) over JSON file $1 and
# replaces the file in one step, only when that changes its content (not
# just its formatting). Never writes over a file jq can't read (SteamVR
# wipes a broken settings file).
json_update() {
	local file=$1 filter=$2 real tmp
	shift 2
	real=$(realpath "$file")
	tmp=$(mktemp "$real.XXXXXX")
	if ! jq --indent 3 "$@" "$filter" "$real" >"$tmp"; then
		rm -f "$tmp"
		echo "error: couldn't read $file as JSON, left it as it is" >&2
		return 1
	fi
	if [ "$(jq -cS . "$tmp")" = "$(jq -cS . "$real")" ]; then
		rm -f "$tmp"
		return 0
	fi
	chmod --reference="$real" "$tmp"
	mv -f "$tmp" "$real"
	echo "updated $file"
}

# SteamVR's settings file (steamvr.vrsettings, created empty if missing:
# SteamVR fills in its defaults around it), in its config folder from its
# registration file, else Steam's. Fails when Steam hasn't run yet.
steamvr_settings_file() {
	local config_dir="" vrpath
	vrpath=$(vrpath_file)
	if [ -f "$vrpath" ]; then
		config_dir=$(jq -r '(.config // [])[0] // empty' "$vrpath" 2>/dev/null || true)
	fi
	if [ -z "$config_dir" ] && root=$(steam_root); then
		config_dir="$root/config"
	fi
	if [ -z "$config_dir" ] || [ ! -d "$config_dir" ]; then
		return 1
	fi
	if [ ! -f "$config_dir/steamvr.vrsettings" ]; then
		echo '{}' >"$config_dir/steamvr.vrsettings"
	fi
	echo "$config_dir/steamvr.vrsettings"
}

# Puts SteamVR driver folder $1 on SteamVR's driver list (external_drivers),
# taking off every other PS VR2 driver: Sony's (in the PlayStation VR2 App,
# with or without Ignition), DriverKit's and upstream Monado's (the
# psvr2-driver folders, and DriverKit's old steamvr-monado-psvr2) all claim
# the headset, and two of them can't run it at once.
register_psvr2_driver() {
	local vrpath
	vrpath=$(vrpath_file)
	if [ ! -f "$vrpath" ]; then
		# What SteamVR writes on its first start (it adds to it then).
		local root steamvr
		root=$(steam_root) || {
			echo "Steam hasn't run for this user yet: nothing to register with." >&2
			return 1
		}
		steamvr=$(steam_app_dir SteamVR || true)
		mkdir -p "$(dirname "$vrpath")"
		jq -n --indent 3 --arg root "$root" --arg steamvr "$steamvr" '{
			config: [$root + "/config"], log: [$root + "/logs"],
			runtime: (if $steamvr == "" then [] else [$steamvr] end),
			external_drivers: [], jsonid: "vrpathreg", version: 1
		}' >"$vrpath"
		echo "created $vrpath"
	fi
	json_update "$vrpath" '
		.external_drivers = (
			[(.external_drivers // [])[]
				| select((test("PlayStation VR2 App") or test("steamvr-monado-psvr2/?$") or test("/psvr2/steamvr-[a-z]+/?$")) | not)]
			+ [$ours]
		)' --arg ours "$1"
}

# Makes $2 a per-user copy of the Monado SteamVR driver folder $1 (in the
# store), made of links: SteamVR needs it at a fixed path, the driver finds
# its resources next to itself (dladdr), and Sony's Sense render models and
# PS VR2 icons go into them. Those are Sony's files, so they are linked from
# the PlayStation VR2 App in the Steam library (when it's installed), as
# DriverKit's build-driver.sh does, and never put in the store. Rebuilt only
# when the driver build or Sony's files change.
prepare_driver_folder() {
	local src=$1 dest=$2 sony="" app side stamp
	if app=$(steam_app_dir "PlayStation VR2 App") &&
		[ -d "$app/SteamVR_Plug-In/resources/rendermodels/playstation_vr2_sense_left" ]; then
		sony="$app/SteamVR_Plug-In/resources"
	fi
	stamp="$src|$sony"
	if [ "$(cat "$dest/.source" 2>/dev/null || true)" = "$stamp" ]; then
		return 0
	fi
	mkdir -p "$(dirname "$dest")"
	rm_tree "$dest.new"
	# Real directories, files linked to the store; directories copied from
	# the store come out read-only.
	cp -rs "$src/." "$dest.new"
	chmod -R u+w "$dest.new"
	if [ -n "$sony" ]; then
		mkdir -p "$dest.new/resources/rendermodels" "$dest.new/resources/icons"
		for side in left right; do
			ln -sfn "$sony/rendermodels/playstation_vr2_sense_$side" "$dest.new/resources/rendermodels/"
		done
		ln -sfn "$sony/icons" "$dest.new/resources/icons/playstation_vr2"
	else
		echo "note: the PlayStation VR2 App isn't installed (steam://install/2580190): SteamVR shows"
		echo "      generic controller models and icons until it is."
	fi
	echo "$stamp" >"$dest.new/.source"
	rm_tree "$dest"
	mv "$dest.new" "$dest"
	echo "SteamVR driver folder: $dest"
}

# Removes the tree at $1, store copies' read-only directories included.
rm_tree() {
	if [ -e "$1" ]; then
		chmod -R u+w "$1"
		rm -rf "$1"
	fi
}
