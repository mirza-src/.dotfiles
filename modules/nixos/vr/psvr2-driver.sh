# psvr2-driver: which SteamVR driver runs this user's PS VR2 (modules/nixos/vr,
# psvr2.nix). One at a time: each claims the headset.
#
#   psvr2-driver ignition    Sony's Windows driver under Proton (Ignition,
#                            PSVR2Toolkit). SteamVR only: no Monado build.
#   psvr2-driver driverkit   PSVR2-DriverKit, native; Monado build "driverkit".
#   psvr2-driver monado      Upstream Monado, native; Monado build "upstream".
#   psvr2-driver apply       sets the chosen driver up again (boot, rebuilds,
#                            Steam updates); the default before any choice.
#   psvr2-driver [status]    what's chosen and registered.
#
# Switching: Ignition's setup when it's chosen, or the driver's folder, on
# SteamVR's driver list alone; its SteamVR settings key on, the others off;
# the Monado build for vr-runtime and monado-service; then vr-runtime apply.
# Only while SteamVR isn't running. The choice is kept in
# ~/.local/state/vr/psvr2-driver. Prepended by the module: $default_driver,
# $drivers (the installed ones), $vr_runtime, and driver_info NAME (prints
# "KEY PLUGIN MONADO SETUP": SteamVR settings key, driver folder in the store
# or "-" for the PS VR2 App's, Monado build or "none", setup command or "-").

state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/vr"
data_dir="${XDG_DATA_HOME:-$HOME/.local/share}/psvr2"

chosen() {
	local d
	d=$(cat "$state_dir/psvr2-driver" 2>/dev/null || echo "$default_driver")
	if installed "$d"; then echo "$d"; else echo "$default_driver"; fi
}

installed() {
	[[ " $drivers " == *" $1 "* ]]
}

# Every installed driver's SteamVR settings key.
all_keys() {
	local d key _
	for d in $drivers; do
		read -r key _ < <(driver_info "$d")
		echo "$key"
	done
}

# Sets driver $1 up; fails (nothing switched) if it can't be.
switch() {
	local name=$1 key plugin monado setup folder settings app
	read -r key plugin monado setup < <(driver_info "$name")

	if [ "$setup" != - ]; then
		"$setup" || return 1
	fi
	if [ "$plugin" = - ]; then
		# Sony's driver in the PS VR2 App, made loadable by Ignition's setup.
		if ! app=$(steam_app_dir "PlayStation VR2 App") ||
			! compgen_exists "$app/SteamVR_Plug-In/bin/linux64" 'driver_*.so'; then
			echo "error: the PlayStation VR2 App isn't set up for Ignition (see above)." >&2
			return 1
		fi
		folder="$app/SteamVR_Plug-In"
	else
		folder="$data_dir/steamvr-$name"
		prepare_driver_folder "$plugin" "$folder"
	fi
	# DriverKit's folder from before psvr2-driver.
	rm_tree "${XDG_DATA_HOME:-$HOME/.local/share}/psvr2-driverkit"

	register_psvr2_driver "$folder" || return 1
	if settings=$(steamvr_settings_file); then
		# Ours on (and out of SteamVR's safe mode after a crash), the others off.
		json_update "$settings" '
			reduce $keys[] as $k (.; .["driver_" + $k].enable = ($k == $ours))
			| .["driver_" + $ours].blocked_by_safe_mode = false
		' --arg ours "$key" --argjson keys "$(all_keys | jq -R . | jq -s .)"
	fi

	mkdir -p "$state_dir"
	echo "$monado" >"$state_dir/monado"
	echo "$name" >"$state_dir/psvr2-driver"
	"$vr_runtime" apply
}

# Whether directory $1 has an entry matching glob $2.
compgen_exists() {
	find "$1" -maxdepth 1 -name "$2" 2>/dev/null | grep -q .
}

status() {
	local name key plugin monado setup registered
	name=$(chosen)
	read -r key plugin monado setup < <(driver_info "$name")
	echo "PS VR2 driver: $name (installed: $drivers)"
	registered=$(jq -r '[(.external_drivers // [])[]] | join(", ")' "$(vrpath_file)" 2>/dev/null || true)
	echo "SteamVR driver list: ${registered:-empty}"
	echo "Monado build: $monado"
}

stop_monado() {
	if systemctl --user --quiet is-active monado.service; then
		systemctl --user stop monado.service
		echo "monado-service stopped (it held the headset)"
	fi
}

case "${1:-status}" in
apply)
	# Quietly leaves things alone while SteamVR runs or before Steam has.
	if steamvr_running || ! steam_root >/dev/null; then
		exit 0
	fi
	switch "$(chosen)" || exit 0
	;;
status) ;;
*)
	if ! installed "$1"; then
		echo "usage: psvr2-driver [${drivers// /|}|apply|status]" >&2
		exit 2
	fi
	if steamvr_running; then
		echo "SteamVR is running and holds the headset: close it, then run psvr2-driver $1 again." >&2
		exit 1
	fi
	if ! steam_root >/dev/null; then
		echo "Steam hasn't run for this user yet: start it once, then run psvr2-driver $1 again." >&2
		exit 1
	fi
	stop_monado
	switch "$1"
	;;
esac
status
