# psvr2-doctor: checks what the PS VR2 needs, as PSVR2-DriverKit's
# launch-steamvr.sh does before a start: the headset on USB and DisplayPort,
# the Sense controllers (paired, connected, readable), Steam, SteamVR and the
# PlayStation VR2 App, the chosen driver and runtime, Monado's socket, and
# the desktop pieces SteamVR's desktop view and WayVR use. Prepended by the
# module: $psvr2_driver and $vr_runtime (the commands). Exit status: the
# number of problems found.

problems=0
ok() { echo "[ok] $*"; }
bad() {
	echo "[!!] $*"
	problems=$((problems + 1))
}
note() { echo "[--] $*"; }

# The headset: USB (Sony 054c:0cde) and the DisplayPort output (its EDID).
headset=""
for dev in /sys/bus/usb/devices/*; do
	if [ "$(cat "$dev/idVendor" 2>/dev/null)" = 054c ] && [ "$(cat "$dev/idProduct" 2>/dev/null)" = 0cde ]; then
		headset=$dev
	fi
done
if [ -n "$headset" ]; then
	node="/dev/bus/usb/$(printf %03d "$(cat "$headset/busnum")")/$(printf %03d "$(cat "$headset/devnum")")"
	if [ -r "$node" ] && [ -w "$node" ]; then
		ok "headset on USB ($node, usable by you)"
	else
		bad "headset on USB, but $node isn't usable by you (udev rules: xr-hardware, an active session)"
	fi
else
	bad "no headset on USB: is the PC adapter on and its USB cable in?"
fi
display=""
for c in /sys/class/drm/card*-*; do
	if [ "$(cat "$c/status" 2>/dev/null)" = connected ] && grep -aq "PS VR2" "$c/edid" 2>/dev/null; then
		display=${c##*/}
	fi
done
if [ -n "$display" ]; then
	ok "headset display on $display"
else
	bad "no headset display: is the adapter's DisplayPort cable in (and the headset on)?"
fi

# The Sense controllers: Bluetooth, then their input device.
if ! bluetoothctl show 2>/dev/null | grep -q "Powered: yes"; then
	bad "Bluetooth is off"
fi
for side in L R; do
	mac=$(bluetoothctl devices 2>/dev/null | awk -v s="($side)" '/Sense Controller/ && index($0, s) { print $2 }' | head -1)
	if [ -z "$mac" ]; then
		bad "Sense controller ($side) isn't paired (bluetoothctl: scan on, pair, trust)"
		continue
	fi
	info=$(bluetoothctl info "$mac")
	if ! grep -q "Trusted: yes" <<<"$info"; then
		bad "Sense controller ($side) isn't trusted: it can't reconnect by itself (bluetoothctl trust $mac)"
	fi
	if ! grep -q "Connected: yes" <<<"$info"; then
		note "Sense controller ($side) is off (press its PS button)"
		continue
	fi
	pid=$([ "$side" = L ] && echo 0E45 || echo 0E46)
	hidraw=""
	for h in /sys/class/hidraw/hidraw*; do
		grep -q "0000054C:0000$pid" "$h/device/uevent" 2>/dev/null && hidraw=/dev/${h##*/}
	done
	if [ -z "$hidraw" ]; then
		bad "Sense controller ($side) is connected but has no input device: disconnect it (bluetoothctl disconnect $mac) and press PS"
	elif [ -r "$hidraw" ]; then
		# Battery: the low nibble of battery_state (0-10 tenths), byte 43 of a
		# Bluetooth input report (0x31; pssense_protocol.h).
		battery=$(timeout 2 head -c 78 "$hidraw" 2>/dev/null | od -An -tu1 -j43 -N1 | tr -d ' ' || true)
		if [ -n "$battery" ]; then
			battery=", battery $(((battery & 15) * 10))%"
		fi
		ok "Sense controller ($side) connected ($hidraw$battery)"
	else
		bad "Sense controller ($side): $hidraw isn't readable by you (udev rules: xr-hardware)"
	fi
done

# Steam and its apps.
if steam_root >/dev/null; then
	for app in SteamVR "PlayStation VR2 App"; do
		if steam_app_dir "$app" >/dev/null; then
			ok "$app installed"
		else
			bad "$app isn't installed"
		fi
	done
else
	bad "Steam hasn't run for you yet"
fi

# The driver and the runtime.
echo
"$psvr2_driver" status | sed 's/^/     /'
"$vr_runtime" status | sed 's/^/     /'
if "$vr_runtime" status | grep -q '^Mode: mixed'; then
	bad "OpenVR and OpenXR point at different runtimes: vr-runtime apply"
fi
if systemctl --user --quiet is-active monado.socket 2>/dev/null; then
	ok "Monado's socket listening"
else
	note "Monado's socket isn't listening (fine with SteamVR)"
fi

# SteamVR's desktop view and WayVR: the screencast portal over PipeWire.
for unit in pipewire.service xdg-desktop-portal.service; do
	if systemctl --user --quiet is-active "$unit"; then
		ok "$unit running"
	else
		note "$unit isn't running (the desktop view needs it)"
	fi
done

echo
if [ "$problems" -eq 0 ]; then
	echo "No problems found."
else
	echo "$problems problem(s) found."
fi
exit "$problems"
