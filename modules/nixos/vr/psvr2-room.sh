# psvr2-room: commands for PSVR2-DriverKit's room in SteamVR (ROOM.md):
#
#   psvr2-room shift X Y Z [YAW]   moves the playspace (metres; YAW: degrees
#                                  about up)
#   psvr2-room reset               undoes the shifts
#   psvr2-room forget              deletes the saved playspace or room anchor
#   psvr2-room anchor-test         (debug) switches to universe 2 without a
#                                  capture
#
# The driver reads one command at a time from ~/.config/monado/room-command
# (its upstream place, $XDG_RUNTIME_DIR, is private to Steam's runtime
# container: pkgs/psvr2-monado) and deletes it, while SteamVR runs with it.

file="${XDG_CONFIG_HOME:-$HOME/.config}/monado/room-command"
number='^-?[0-9]+([.][0-9]+)?$'

case "${1:-}" in
shift)
	if [ $# -lt 4 ] || [ $# -gt 5 ]; then
		echo "usage: psvr2-room shift X Y Z [YAW]" >&2
		exit 2
	fi
	for v in "${@:2}"; do
		if ! [[ $v =~ $number ]]; then
			echo "psvr2-room: $v isn't a number" >&2
			exit 2
		fi
	done
	command="$*"
	;;
reset | forget | anchor-test)
	command=$1
	;;
*)
	echo "usage: psvr2-room shift X Y Z [YAW] | reset | forget | anchor-test" >&2
	exit 2
	;;
esac

if ! steamvr_running; then
	echo "note: SteamVR isn't running; the driver reads the command when it starts."
fi
mkdir -p "$(dirname "$file")"
echo "$command" >"$file"
echo "sent: $command"
