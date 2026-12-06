// Hand everything created on the volumes shared with Windows to one owner
// (modules/nixos/windows.nix). WinBtrfs maps every Windows account to it, but
// Linux records whoever created a file, and only root can change that.
//
//	shared-watch <uid> <gid> <mount>...
//
// inotify watches every directory (so writes from inside Steam's and Proton's
// containers count too, whatever mounts they use) for new files, directories
// and symlinks, moves in, writes and permission changes. Each gets the owner,
// group read/write (group execute where its owner may execute, setgid on
// directories); a new directory is watched and its contents fixed. What
// Windows wrote is put right at boot by shared-setup.
package main

import (
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"unsafe"
)

const mask = syscall.IN_CREATE | syscall.IN_MOVED_TO | syscall.IN_MOVED_FROM |
	syscall.IN_ATTRIB | syscall.IN_CLOSE_WRITE | syscall.IN_ONLYDIR | syscall.IN_DONT_FOLLOW

var (
	uid, gid int
	fd       int
	roots    []string
	paths    = map[int32]string{} // watch descriptor -> directory

	outOfWatches bool // warned once
)

func main() {
	if len(os.Args) < 4 {
		fmt.Fprintln(os.Stderr, "usage: shared-watch <uid> <gid> <mount>...")
		os.Exit(2)
	}
	var err error
	if uid, err = strconv.Atoi(os.Args[1]); err != nil {
		fail(err)
	}
	if gid, err = strconv.Atoi(os.Args[2]); err != nil {
		fail(err)
	}
	roots = os.Args[3:]
	if fd, err = syscall.InotifyInit1(syscall.IN_CLOEXEC); err != nil {
		fail(fmt.Errorf("inotify_init: %w", err))
	}
	for _, root := range roots {
		walk(root, false) // shared-setup fixes what is there at boot
	}
	fmt.Printf("watching %d directories in %s\n", len(paths), strings.Join(roots, " "))

	moves := map[uint32]string{} // rename cookie -> old path of a directory
	buf := make([]byte, 256*1024)
	for {
		n, err := syscall.Read(fd, buf)
		if err == syscall.EINTR {
			continue
		}
		if err != nil {
			fail(err)
		}
		for off := 0; off+syscall.SizeofInotifyEvent <= n; {
			ev := (*syscall.InotifyEvent)(unsafe.Pointer(&buf[off]))
			name := strings.TrimRight(string(buf[off+syscall.SizeofInotifyEvent:off+syscall.SizeofInotifyEvent+int(ev.Len)]), "\x00")
			off += syscall.SizeofInotifyEvent + int(ev.Len)
			handle(ev, name, moves)
		}
	}
}

func handle(ev *syscall.InotifyEvent, name string, moves map[uint32]string) {
	switch {
	case ev.Mask&syscall.IN_Q_OVERFLOW != 0:
		fmt.Println("event queue overflowed; rescanning")
		for _, root := range roots {
			walk(root, true)
		}
		return
	case ev.Mask&syscall.IN_IGNORED != 0:
		delete(paths, ev.Wd)
		return
	}
	dir, ok := paths[ev.Wd]
	if !ok {
		return
	}
	path := filepath.Join(dir, name)
	if skip(path) {
		return
	}
	isDir := ev.Mask&syscall.IN_ISDIR != 0

	switch {
	case ev.Mask&syscall.IN_MOVED_FROM != 0:
		if isDir {
			moves[ev.Cookie] = path
		}
		return
	case ev.Mask&syscall.IN_MOVED_TO != 0 && isDir:
		if old, ok := moves[ev.Cookie]; ok { // moved within: watches stay, paths change
			delete(moves, ev.Cookie)
			for wd, p := range paths {
				if p == old || strings.HasPrefix(p, old+"/") {
					paths[wd] = path + strings.TrimPrefix(p, old)
				}
			}
			fix(path)
		} else { // moved in from elsewhere
			walk(path, true)
		}
	case ev.Mask&syscall.IN_CREATE != 0 && isDir:
		walk(path, true) // and whatever was created in it before the watch
	default:
		fix(path)
	}
}

// walk watches every directory under path, fixing entries if asked.
func walk(path string, fixing bool) {
	filepath.WalkDir(path, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if skip(p) {
			return filepath.SkipDir
		}
		if fixing {
			fix(p)
		}
		if d.IsDir() {
			wd, err := syscall.InotifyAddWatch(fd, p, mask)
			if err == syscall.ENOSPC {
				if !outOfWatches {
					fmt.Fprintf(os.Stderr, "out of inotify watches at %d directories "+
						"(fs.inotify.max_user_watches): new files in unwatched ones wait for shared-setup at boot\n", len(paths))
					outOfWatches = true
				}
				return nil
			}
			if err != nil {
				fmt.Fprintln(os.Stderr, p+":", err)
				return nil
			}
			paths[int32(wd)] = p
		}
		return nil
	})
}

// steamOwn are Steam's own Linux-only working folders in a library: the
// runtime's container scratch space, Proton prefixes, shader caches and
// download staging. Steam and pressure-vessel change modes and timestamps
// there, which only a file's owner may do, so they stay whoever's Steam made
// them (Windows doesn't use them).
var steamOwn = regexp.MustCompile(`/steamapps/(compatdata|shadercache|downloading|temp)(/|$)|/steamapps/common/SteamLinuxRuntime[^/]*/var(/|$)`)

// skip leaves the Windows setup files root's (shared-setup), and Steam's own
// folders to Steam.
func skip(path string) bool {
	if steamOwn.MatchString(path) {
		return true
	}
	for _, root := range roots {
		if path == root+"/.windows" || strings.HasPrefix(path, root+"/.windows/") {
			return true
		}
	}
	return false
}

func fix(path string) {
	var st syscall.Stat_t
	if syscall.Lstat(path, &st) != nil {
		return
	}
	kind := st.Mode & syscall.S_IFMT
	mode := st.Mode & 0o7777
	// Group access first, then the owner: never a moment where the file is
	// `shared`'s without the group being able to use it.
	if kind != syscall.S_IFLNK { // a symlink's own mode means nothing
		want := mode | 0o060
		if mode&0o100 != 0 {
			want |= 0o010
		}
		if kind == syscall.S_IFDIR {
			want |= 0o2070
		}
		if want != mode {
			if err := syscall.Chmod(path, want); err != nil {
				fmt.Fprintln(os.Stderr, path+":", err)
				return
			}
			mode = want
		}
	}
	if int(st.Uid) != uid || int(st.Gid) != gid {
		if err := syscall.Lchown(path, uid, gid); err != nil {
			fmt.Fprintln(os.Stderr, path+":", err)
			return
		}
		// chown clears setuid/setgid on files; group rwx stays.
		if kind == syscall.S_IFREG && mode&0o6000 != 0 {
			syscall.Chmod(path, mode&^0o4000)
		}
	}
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, "shared-watch:", err)
	os.Exit(1)
}
