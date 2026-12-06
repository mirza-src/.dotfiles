// Start VR from a PS VR2 Sense controller (modules/nixos/vr): pressing its PS
// button while nothing VR runs starts the session for the current runtime,
// SteamVR or wayvr on Monado (which starts monado-service through its socket).
//
//	psvr2-launcher -mode auto|steamvr|monado -steamvr <cmd> -wayvr <cmd>
//
// -mode auto follows the user's OpenXR runtime (vr-runtime): SteamVR's
// file means SteamVR, anything else Monado. A press is the PS button in a
// controller's input reports, from its first one (a press that wakes it
// counts while the button is still down).
//
// Commands start with systemd-run --user, in the user's session and outside
// this service. With -wayvr-steamvr it also keeps wayvr running next to
// SteamVR (wayvrWithSteamVR).
package main

import (
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

var (
	mode    = flag.String("mode", "auto", "auto, steamvr or monado")
	steamvr = flag.String("steamvr", "steam steam://rungameid/250820", "command starting SteamVR")
	wayvr   = flag.String("wayvr", "wayvr --show", "command starting wayvr")

	wayvrSteamVR = flag.String("wayvr-steamvr", "", "command starting wayvr with SteamVR (empty: not)")

	mu       sync.Mutex
	lastFire time.Time
)

const cooldown = 20 * time.Second

func main() {
	flag.Parse()
	// Run as the user by a system service: systemd-run --user reaches the
	// user's own systemd (and so the session) through its runtime folder.
	run := fmt.Sprintf("/run/user/%d", os.Getuid())
	if os.Getenv("XDG_RUNTIME_DIR") == "" {
		os.Setenv("XDG_RUNTIME_DIR", run)
	}
	if os.Getenv("DBUS_SESSION_BUS_ADDRESS") == "" {
		os.Setenv("DBUS_SESSION_BUS_ADDRESS", "unix:path="+run+"/bus")
	}
	if *wayvrSteamVR != "" {
		go wayvrWithSteamVR()
	}
	for {
		seen := map[string]bool{}
		for _, dev := range senseDevices() {
			seen[dev] = true
			devMu.Lock()
			watching := devices[dev]
			devMu.Unlock()
			if watching {
				continue
			}
			// Opened once the user may (logged in: the seat's ACL).
			f, err := os.Open(dev)
			devMu.Lock()
			devices[dev] = err == nil
			devMu.Unlock()
			if err == nil {
				go watch(dev, f)
			}
		}
		devMu.Lock()
		for dev := range devices {
			if !seen[dev] {
				delete(devices, dev)
			}
		}
		devMu.Unlock()
		time.Sleep(500 * time.Millisecond)
	}
}

var (
	devMu   sync.Mutex
	devices = map[string]bool{} // connected controllers: true while watched
)

// senseDevices lists the hidraw nodes of connected Sense controllers.
func senseDevices() []string {
	var devs []string
	nodes, _ := filepath.Glob("/sys/class/hidraw/hidraw*")
	for _, node := range nodes {
		uevent, err := os.ReadFile(filepath.Join(node, "device", "uevent"))
		if err != nil {
			continue
		}
		s := string(uevent)
		if strings.Contains(s, "0000054C:00000E45") || strings.Contains(s, "0000054C:00000E46") {
			devs = append(devs, "/dev/"+filepath.Base(node))
		}
	}
	return devs
}

// watch reads dev's input reports until it goes away, firing on PS presses.
// hidraw hands every reader all reports, so the runtime's driver loses none.
func watch(dev string, f *os.File) {
	defer f.Close()
	defer func() { // gone (or unreadable): forget it
		devMu.Lock()
		delete(devices, dev)
		devMu.Unlock()
	}()
	buf := make([]byte, 128)
	pressed := false
	for {
		n, err := f.Read(buf)
		if err != nil {
			return
		}
		down := psButton(buf[:n])
		if down && !pressed {
			fire("PS button (" + dev + ")")
		}
		pressed = down
	}
}

// psButton reports the PS button (pssense_protocol.h: buttons[1] bit 4) in
// a Bluetooth (0x31: id, header, then the common part) or USB (0x01: id,
// then the common part) input report; buttons start 7 bytes into the part.
func psButton(r []byte) bool {
	switch {
	case len(r) > 10 && r[0] == 0x31:
		return r[10]&0x10 != 0
	case len(r) > 9 && r[0] == 0x01:
		return r[9]&0x10 != 0
	}
	return false
}

// fire starts the current runtime's session unless one runs.
func fire(why string) {
	mu.Lock()
	defer mu.Unlock()
	if time.Since(lastFire) < cooldown {
		return
	}
	m := *mode
	if m == "auto" {
		m = runtimeMode()
	}
	var cmd string
	switch {
	case running("vrserver"):
		return // SteamVR holds the headset; its PS button is the dashboard
	case m == "steamvr":
		cmd = *steamvr
	case running("wayvr"):
		return
	default:
		cmd = *wayvr
	}
	lastFire = time.Now()
	fmt.Printf("%s: starting %s (%s)\n", why, m, cmd)
	start(cmd)
}

// runtimeMode is the user's OpenXR runtime as vr-runtime sets it.
func runtimeMode() string {
	config := os.Getenv("XDG_CONFIG_HOME")
	if config == "" {
		config = filepath.Join(os.Getenv("HOME"), ".config")
	}
	target, _ := os.Readlink(filepath.Join(config, "openxr", "1", "active_runtime.json"))
	if strings.Contains(target, "steamxr") {
		return "steamvr"
	}
	return "monado"
}

// running reports whether a process named name (its comm) runs.
func running(name string) bool {
	procs, _ := filepath.Glob("/proc/[0-9]*/comm")
	for _, p := range procs {
		if comm, err := os.ReadFile(p); err == nil && strings.TrimSpace(string(comm)) == name {
			return true
		}
	}
	return false
}

// wayvrWithSteamVR keeps wayvr running alongside SteamVR, as DriverKit's
// "Start WayVR with SteamVR": started once SteamVR's compositor runs (its
// panels hidden until Options is pressed, so it stays off the dashboard),
// started again if it stops while SteamVR runs; it quits with SteamVR.
func wayvrWithSteamVR() {
	var last time.Time
	for {
		time.Sleep(2 * time.Second)
		if !running("vrcompositor") || running("wayvr") || time.Since(last) < 10*time.Second {
			continue
		}
		last = time.Now()
		fmt.Printf("SteamVR's compositor runs: starting wayvr (%s)\n", *wayvrSteamVR)
		start(*wayvrSteamVR)
	}
}

// start runs cmd with systemd-run --user, in the user's session.
func start(cmd string) {
	args := append([]string{"--user", "--collect", "--quiet", "--"}, strings.Fields(cmd)...)
	if out, err := exec.Command("systemd-run", args...).CombinedOutput(); err != nil {
		fmt.Fprintf(os.Stderr, "systemd-run %s: %v %s\n", cmd, err, out)
	}
}
