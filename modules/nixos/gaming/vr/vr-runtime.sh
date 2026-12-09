# vr-runtime: which VR runtime this user's games get (modules/nixos/vr).
#
#   vr-runtime steamvr   SteamVR: OpenVR games get SteamVR, OpenXR games
#                        SteamVR's OpenXR runtime. Stops monado-service, which
#                        would hold the headset.
#   vr-runtime monado    Monado (monado-service, started by its socket): OpenXR
#                        games get Monado, OpenVR games xrizer (OpenVR on top
#                        of OpenXR). Only while SteamVR isn't running, and only
#                        with a Monado build for the headset (psvr2-driver
#                        picks it for the PS VR2).
#   vr-runtime apply     sets the chosen runtime again (boot, rebuilds,
#                        psvr2-driver); the default before any choice. Starting
#                        SteamVR makes it the OpenVR runtime again: this undoes
#                        that.
#   vr-runtime [status]  what's set and running; warns when OpenVR and OpenXR
#                        point at different runtimes.
#
# Both written per user (~/.config/openvr/openvrpaths.vrpath "runtime",
# ~/.config/openxr/1/active_runtime.json): that's what Steam's runtime
# container sees, unlike /etc. The choice is kept in
# ~/.local/state/vr/runtime, the Monado build in ~/.local/state/vr/monado
# ("none": no Monado for the headset). Prepended by the module:
# $default_runtime, $default_monado, $xrizer_dir, and monado_manifest().

state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/vr"
openxr_file="${XDG_CONFIG_HOME:-$HOME/.config}/openxr/1/active_runtime.json"
vrpath=$(vrpath_file)

# The Monado build in use, or "none".
monado_build() {
	local build
	build=$(cat "$state_dir/monado" 2>/dev/null || echo "$default_monado")
	if [ "$build" != none ] && monado_manifest "$build" >/dev/null; then
		echo "$build"
	else
		echo none
	fi
}

chosen() {
	cat "$state_dir/runtime" 2>/dev/null || echo "$default_runtime"
}

# Which runtime a path belongs to: steamvr, monado or other.
runtime_of() {
	case "$1" in
	*xrizer* | *monado*) echo monado ;;
	*SteamVR* | *steamxr*) echo steamvr ;;
	*) echo other ;;
	esac
}

monado_running() {
	systemctl --user --quiet is-active monado.service
}

status() {
	local openvr="" openxr="" vr xr running=""
	if [ -f "$vrpath" ]; then
		openvr=$(jq -r '(.runtime // [])[0] // ""' "$vrpath")
	fi
	if [ -n "$openvr" ]; then
		echo "OpenVR runtime: $openvr"
	else
		echo "OpenVR runtime: not set (no $vrpath yet; SteamVR creates it)"
	fi
	if [ -L "$openxr_file" ]; then
		openxr=$(readlink "$openxr_file")
		echo "OpenXR runtime: $openxr"
	elif [ -e "$openxr_file" ]; then
		openxr=$openxr_file
		echo "OpenXR runtime: $openxr_file (a file of its own)"
	else
		openxr=monado
		echo "OpenXR runtime: the system default (/etc/xdg/openxr/1/active_runtime.json)"
	fi
	echo "Chosen: $(chosen); Monado build: $(monado_build)"
	if [ -n "$openvr" ]; then
		vr=$(runtime_of "$openvr")
		xr=$(runtime_of "$openxr")
		if [ "$vr" = "$xr" ]; then
			echo "Mode: $vr"
		else
			echo "Mode: mixed (OpenVR: $vr, OpenXR: $xr): run vr-runtime apply"
		fi
	fi
	if steamvr_running; then running="SteamVR"; fi
	if monado_running; then running="${running:+$running, }monado-service"; fi
	echo "Running: ${running:-neither}"
}

# Puts $1 first in openvrpaths.vrpath's runtime list (SteamVR and Proton
# hand games the first one), dropping xrizer builds of other generations.
set_openvr_runtime() {
	if [ ! -f "$vrpath" ]; then
		mkdir -p "$(dirname "$vrpath")"
		echo '{"version": 1, "jsonid": "vrpathreg"}' >"$vrpath"
	fi
	json_update "$vrpath" '
		.runtime = ([$first] + [(.runtime // [])[] | select(. != $first and (test("-xrizer-[^/]*/lib/xrizer/?$") | not))])
	' --arg first "$1"
}

set_openxr_runtime() {
	mkdir -p "$(dirname "$openxr_file")"
	if [ "$(readlink "$openxr_file" 2>/dev/null || true)" != "$1" ]; then
		ln -sfn "$1" "$openxr_file"
		echo "OpenXR runtime set to $1"
	fi
}

use_steamvr() {
	local steamvr
	if ! steamvr=$(steam_app_dir SteamVR); then
		echo "SteamVR isn't installed (steam://install/250820)." >&2
		return 1
	fi
	set_openvr_runtime "$steamvr"
	set_openxr_runtime "$steamvr/steamxr_linux64.json"
	if monado_running; then
		systemctl --user stop monado.service
		echo "monado-service stopped (it held the headset)"
	fi
}

use_monado() {
	local build
	build=$(monado_build)
	if [ "$build" = none ]; then
		echo "No Monado build for the headset's driver (psvr2-driver: Ignition has none)." >&2
		return 1
	fi
	if steamvr_running; then
		echo "SteamVR is running and holds the headset: close it, then run vr-runtime monado again." >&2
		return 1
	fi
	set_openvr_runtime "$xrizer_dir"
	set_openxr_runtime "$(monado_manifest "$build")"
	# A running monado-service of another build holds the headset (the
	# service records the build it started).
	if monado_running && [ "$(cat "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/vr-monado-build" 2>/dev/null || true)" != "$build" ]; then
		systemctl --user stop monado.service
	fi
}

save() {
	mkdir -p "$state_dir"
	echo "$1" >"$state_dir/runtime"
}

case "${1:-status}" in
steamvr)
	use_steamvr
	save steamvr
	;;
monado)
	use_monado
	save monado
	echo "Restart Steam if it was started before Monado was set up: its games get Monado's"
	echo "socket from Steam's environment (programs.gaming.steamProfile)."
	;;
apply)
	# Quietly leaves things alone while SteamVR runs (it holds the headset)
	# or Steam hasn't run yet; Monado falls back to SteamVR without a build.
	if steamvr_running || ! steam_root >/dev/null; then
		exit 0
	fi
	if [ "$(chosen)" = monado ] && [ "$(monado_build)" != none ]; then
		use_monado
	else
		use_steamvr
	fi
	exit 0
	;;
status) ;;
*)
	echo "usage: vr-runtime [steamvr|monado|apply|status]" >&2
	exit 2
	;;
esac
status
