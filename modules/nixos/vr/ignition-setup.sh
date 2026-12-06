# psvr2-ignition-setup: applies the PSVR2Toolkit wiki's Linux steps
# (github.com/BnuuySolutions/PSVR2Toolkit/wiki/Linux-support) to the
# PlayStation VR2 App in the Steam library, from the release files in
# $ign_pkg (prepended by the module). Idempotent: run by psvr2-driver when
# Ignition is (or becomes) the PS VR2 driver, at boot, on rebuilds and after
# Steam updates. None of Ignition's own scripts is run; this does what they
# do:
#
#   1. Ignition, copied to ~/.local/share/psvr2-ignition/ignition (a fixed
#      path SteamVR's runtime container can see; ignition.json names it).
#   2. install_ignition.sh: bin/linux64 in Sony's driver folder with
#      ignition.json, Ignition's support files and driver_<name>.so -> the
#      Ignition shim.
#   3. PSVR2Toolkit: Sony's bin/win64/driver_playstation_vr2.dll renamed to
#      driver_playstation_vr2_orig.dll, the toolkit's files put next to it.
#   4. SteamVRLinuxFixes, as its install.sh installs it for one user
#      (~/.local/lib, ~/.local/share/vulkan/implicit_layer.d).
#
# driver_install.sh's part, the driver folder on SteamVR's driver list, and
# SteamVR as the runtime are psvr2-driver's and vr-runtime's.
#
# psvr2-ignition-setup --revert takes 2 and 3 back, and the folder off the
# driver list.

if steamvr_running; then
	echo "SteamVR is running: close it, then run psvr2-ignition-setup again."
	exit 0
fi

if ! app=$(steam_app_dir "PlayStation VR2 App"); then
	echo "The PlayStation VR2 App isn't installed. In Steam, install SteamVR (steam://install/250820),"
	echo "Proton Experimental (steam://install/1493710) and the PlayStation VR2 App (steam://install/2580190),"
	echo "then run psvr2-ignition-setup (or log in again)."
	exit 0
fi
plugin="$app/SteamVR_Plug-In"
if [ ! -f "$plugin/driver.vrdrivermanifest" ]; then
	echo "error: no driver.vrdrivermanifest in $plugin: is the PlayStation VR2 App fully installed?" >&2
	exit 1
fi
name=$(jq -r .name "$plugin/driver.vrdrivermanifest")
if [ "$name" != playstation_vr2 ]; then
	# PSVR2Toolkit only ships driver_playstation_vr2.dll.
	echo "error: Sony's driver is called '$name' now, not playstation_vr2: PSVR2Toolkit won't fit it." >&2
	exit 1
fi
linux64="$plugin/bin/linux64"
win64="$plugin/bin/win64"
dll="$win64/driver_$name.dll"
orig="$win64/driver_${name}_orig.dll"

if [ "${1:-}" = --revert ]; then
	if [ -f "$orig" ]; then
		mv -f "$orig" "$dll"
		echo "Sony's driver_$name.dll put back."
	fi
	rm -rf "$linux64"
	vrpath=$(vrpath_file)
	if [ -f "$vrpath" ]; then
		json_update "$vrpath" '.external_drivers = [(.external_drivers // [])[] | select(test("PlayStation VR2 App") | not)]'
	fi
	echo "Ignition removed. PSVR2Toolkit's extra files are still in $win64: verify the app's files in Steam to clean up."
	exit 0
fi

# Copies $1 to $2 with mode $3 unless it's already there.
put() {
	if ! cmp -s "$1" "$2"; then
		install -D -m "$3" "$1" "$2"
		echo "installed $2"
	fi
}

root=$(steam_root)
# Ignition's proton script only looks for Proton in Steam's own folder
# (steamapps/common/Proton*, or any compatibilitytools.d/* with a proton
# script). Steam installs Proton next to the first game that needs it, which
# may be another library: link it into compatibilitytools.d (Steam itself
# skips it there, as it has no compatibilitytool.vdf).
if [ ! -x "$root/steamapps/common/Proton - Experimental/proton" ]; then
	if proton_dir=$(steam_app_dir "Proton - Experimental") && [ -x "$proton_dir/proton" ]; then
		link="$root/compatibilitytools.d/Proton Experimental (Ignition)"
		if [ "$(readlink "$link" 2>/dev/null || true)" != "$proton_dir" ]; then
			mkdir -p "$(dirname "$link")"
			ln -sfn "$proton_dir" "$link"
			echo "linked $link -> $proton_dir"
		fi
	else
		echo "warning: Proton Experimental isn't installed (steam://install/1493710): Ignition needs it for Sony's driver."
	fi
fi

# 1. Ignition, where the container sees it.
ignition="${XDG_DATA_HOME:-$HOME/.local/share}/psvr2-ignition/ignition"
for f in "$ign_pkg"/ignition/*; do
	case "$f" in
	*.sh | */proton) put "$f" "$ignition/${f##*/}" 755 ;;
	*) put "$f" "$ignition/${f##*/}" 644 ;;
	esac
done

# 2. install_ignition.sh's part.
mkdir -p "$linux64"
config=$(jq -n --indent 4 --arg exe "$ignition/ignition_server.exe" --arg dll "../win64/driver_$name.dll" \
	'{server_exe: $exe, driver_dll: $dll, wine_cmd: ["./launch_serverhelper.sh"], wait_for_debugger: false}')
if [ "$(cat "$linux64/ignition.json" 2>/dev/null || true)" != "$config" ]; then
	echo "$config" >"$linux64/ignition.json"
	echo "installed $linux64/ignition.json"
fi
for f in proton launch_serverhelper.sh driver_install.sh driver_uninstall.sh; do
	put "$ign_pkg/ignition/$f" "$linux64/$f" 755
done
put "$ign_pkg/ignition/wine_hidraw.reg" "$linux64/wine_hidraw.reg" 644
if [ "$(readlink "$linux64/driver_$name.so" 2>/dev/null || true)" != "$ignition/libdriver_ignition.so" ]; then
	ln -sfn "$ignition/libdriver_ignition.so" "$linux64/driver_$name.so"
	echo "linked $linux64/driver_$name.so"
fi

# Ignition's Proton prefix (~/.proton, its script's fallback), made now with
# what launch_serverhelper.sh runs first: on SteamVR's first start, creating
# it takes longer than SteamVR waits for a driver to load (~20 s), which then
# counts as a crash and puts SteamVR into safe mode.
if [ ! -d "$HOME/proton" ] && [ ! -d "$HOME/.proton/pfx" ]; then
	echo "creating Ignition's Proton prefix in ~/.proton (once, takes a while)"
	if ! (cd "$linux64" && timeout 600 "$steam_run" ./proton run reg import ./wine_hidraw.reg >/dev/null 2>&1); then
		echo "warning: creating the prefix failed; SteamVR's first start may time out once (start it again)."
	fi
fi

# 3. PSVR2Toolkit. A driver_playstation_vr2.dll that isn't the toolkit's is
# Sony's: a fresh install, or a Steam update that put it back.
toolkit="$ign_pkg/toolkit"
if [ -f "$dll" ] && ! cmp -s "$dll" "$toolkit/driver_$name.dll"; then
	mv -f "$dll" "$orig"
	echo "Sony's driver moved to $orig"
fi
if [ ! -f "$orig" ]; then
	echo "error: Sony's driver isn't in $win64: verify the PlayStation VR2 App's files in Steam, then run again." >&2
	exit 1
fi
for f in "$toolkit"/*; do
	put "$f" "$win64/${f##*/}" 755
done

# 4. SteamVRLinuxFixes. It only acts inside vrcompositor.
put "$ign_pkg/linux-fixes/libsteamvr_linux_fixes.so" "$HOME/.local/lib/libsteamvr_linux_fixes.so" 755
put "$ign_pkg/linux-fixes/VkLayer_steamvr_linux_fixes.json" \
	"$HOME/.local/share/vulkan/implicit_layer.d/VkLayer_steamvr_linux_fixes.json" 644

echo "PS VR2 via Ignition set up in $plugin."
