// Case lighting of the Legion Tower 7i (Lenovo ITE 8297, USB 17ef:c955).
// Protocol from OpenRGB's LenovoMotherboardController: HID feature report
// 0xCC. "0xCC 0x60" reads back one 6-byte record per zone (mode, speed,
// brightness, r, g, b) for zones 0x10-0x18; mode 0 is off. On board 376A
// every zone write may also go to the controller's flash, so off survives
// a power cycle (and deep sleep, which cuts the controller's power).
package main

import (
	"bytes"
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"unsafe"
)

const (
	hidID     = "HID_ID=0003:000017EF:0000C955"
	report    = 0xCC
	reportLen = 64
	firstZone = 0x10
	zoneCount = 9

	cmdQuery = 0x60
	cmdSync  = 0x42
	cmdApply = 0x2D
)

var commands = []struct{ name, desc string }{
	{"on", "restore the lighting saved by off"},
	{"off", "turn all zones off (remembers them for on)"},
	{"toggle", "switch between on and off (default)"},
	{"status", "print on or off"},
	{"sleep-mode", "print the mem_sleep mode for the current state"},
}

// zone is one record: mode, speed, brightness, r, g, b.
type zone [6]byte

// ioc is _IOC(_IOC_READ|_IOC_WRITE, 'H', nr, size).
func ioc(nr, size uintptr) uintptr {
	return 3<<30 | size<<16 | 'H'<<8 | nr
}

var (
	hidiocSFeature = ioc(0x06, reportLen)
	hidiocGFeature = ioc(0x07, reportLen)
)

func ioctl(f *os.File, req uintptr, buf []byte) error {
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, f.Fd(), req, uintptr(unsafe.Pointer(&buf[0])))
	if errno != 0 {
		return errno
	}
	return nil
}

func findDevice() (string, error) {
	uevents, _ := filepath.Glob("/sys/class/hidraw/*/device/uevent")
	for _, uevent := range uevents {
		data, err := os.ReadFile(uevent)
		if err == nil && bytes.Contains(data, []byte(hidID)) {
			return "/dev/" + filepath.Base(filepath.Dir(filepath.Dir(uevent))), nil
		}
	}
	return "", fmt.Errorf("controller 17ef:c955 not found")
}

func send(f *os.File, payload ...byte) error {
	buf := make([]byte, reportLen)
	buf[0] = report
	copy(buf[1:], payload)
	return ioctl(f, hidiocSFeature, buf)
}

func readZones(f *os.File) ([]zone, error) {
	if err := send(f, cmdQuery); err != nil {
		return nil, err
	}
	buf := make([]byte, reportLen)
	buf[0] = report
	if err := ioctl(f, hidiocGFeature, buf); err != nil {
		return nil, err
	}
	zones := make([]zone, zoneCount)
	for i := range zones {
		copy(zones[i][:], buf[5+6*i:])
	}
	return zones, nil
}

func writeZones(f *os.File, zones []zone) error {
	for i, z := range zones {
		id := byte(firstZone + i)
		if err := send(f, append([]byte{id}, z[:]...)...); err != nil {
			return err
		}
		// Second packet as Lenovo's software (and OpenRGB) sends it.
		second := make([]byte, 32, 39)
		second[0], second[1] = 0x28, 0x06
		second = append(append(second, id), z[:]...)
		if err := send(f, second...); err != nil {
			return err
		}
	}
	if err := send(f, cmdSync, 0, 0); err != nil {
		return err
	}
	return send(f, cmdApply, 0xFF, 0xFF)
}

func isOn(zones []zone) bool {
	for _, z := range zones {
		if z[0] != 0 {
			return true
		}
	}
	return false
}

func stateFile() string {
	dir := os.Getenv("XDG_STATE_HOME")
	if dir == "" {
		home, _ := os.UserHomeDir()
		dir = filepath.Join(home, ".local", "state")
	}
	return filepath.Join(dir, "legion-lights", "zones")
}

func off(f *os.File, zones []zone) error {
	if isOn(zones) {
		lines := make([]string, len(zones))
		for i, z := range zones {
			lines[i] = hex.EncodeToString(z[:])
		}
		path := stateFile()
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			return err
		}
		if err := os.WriteFile(path, []byte(strings.Join(lines, "\n")+"\n"), 0o644); err != nil {
			return err
		}
	}
	dark := make([]zone, len(zones))
	for i, z := range zones {
		dark[i] = z
		dark[i][0] = 0
	}
	return writeZones(f, dark)
}

func loadSaved() []zone {
	data, err := os.ReadFile(stateFile())
	if err != nil {
		return nil
	}
	var saved []zone
	for _, line := range strings.Fields(string(data)) {
		b, err := hex.DecodeString(line)
		if err != nil || len(b) != len(zone{}) {
			return nil
		}
		saved = append(saved, zone(b))
	}
	return saved
}

func on(f *os.File, zones []zone) error {
	saved := loadSaved()
	if len(saved) != zoneCount || !isOn(saved) {
		// Nothing saved: static, full brightness, keep the stored colours.
		saved = make([]zone, len(zones))
		for i, z := range zones {
			saved[i] = zone{1, z[1], 4, z[3], z[4], z[5]}
		}
	}
	return writeZones(f, saved)
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: legion-lights [command]")
	for _, c := range commands {
		fmt.Fprintf(os.Stderr, "  %-12s %s\n", c.name, c.desc)
	}
	os.Exit(2)
}

func run(cmd string) error {
	path, err := findDevice()
	if err != nil {
		return err
	}
	f, err := os.OpenFile(path, os.O_RDWR, 0)
	if err != nil {
		return err
	}
	defer f.Close()

	zones, err := readZones(f)
	if err != nil {
		return err
	}
	lit := isOn(zones)
	switch {
	case cmd == "status":
		fmt.Println(map[bool]string{true: "on", false: "off"}[lit])
	case cmd == "sleep-mode":
		// Deep sleep cuts the controller's power; s2idle keeps it lit.
		fmt.Println(map[bool]string{true: "s2idle", false: "deep"}[lit])
	case cmd == "off" || (cmd == "toggle" && lit):
		return off(f, zones)
	default:
		return on(f, zones)
	}
	return nil
}

func main() {
	cmd := "toggle"
	if len(os.Args) > 1 {
		cmd = os.Args[1]
	}
	known := false
	for _, c := range commands {
		known = known || c.name == cmd
	}
	if !known {
		usage()
	}
	if err := run(cmd); err != nil {
		fmt.Fprintln(os.Stderr, "legion-lights:", err)
		os.Exit(1)
	}
}
