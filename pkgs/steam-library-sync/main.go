// Register Steam libraries and queue missing games for download
// (modules/steam-games.nix).
//
//	steam-library-sync [-restart] <games.json>...
//
// Run as the user, with one or more game lists (JSON), merged in order; a
// later list wins per game, missing files are skipped, and a leading ~/ is the
// user's home:
//
//	{"libraries": {"shared": "/mnt/shared/Games/SteamLibrary"},
//	 "apps": {"1091500": {"name": "Cyberpunk 2077", "library": "shared"}}}
//
// "local" is Steam's own library (~/.local/share/Steam); a game for a library
// this machine doesn't have goes there. For a game in no library yet, a
// minimal app manifest marked as a queued download goes into its library,
// and Steam downloads it when it starts. Nothing is ever removed or
// overwritten: installed games missing from the lists are only reported.
//
// Steam only reads its library files at startup, so changes wait while it
// runs; with -restart, once no game is running, Steam is closed, the games
// are queued, and Steam starts again (in the tray) to download them.
package main

import (
	"bufio"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"io"
	"math/big"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// StateFlags UpdateRequired | UpdateStarted: what Steam writes for a queued download.
const queuedDownload = "1026"

type app struct {
	Name    string `json:"name"`
	Library string `json:"library"`
}

type config struct {
	Libraries map[string]string `json:"libraries"`
	Apps      map[string]app    `json:"apps"`
}

func main() {
	args := os.Args[1:]
	restart := len(args) > 0 && args[0] == "-restart"
	if restart {
		args = args[1:]
	}
	if len(args) == 0 {
		fmt.Fprintln(os.Stderr, "usage: steam-library-sync [-restart] <games.json>...")
		os.Exit(2)
	}
	if err := run(args, restart); err != nil {
		fmt.Fprintln(os.Stderr, "steam-library-sync:", err)
		os.Exit(1)
	}
}

// merge reads the game lists in order; later ones win, missing ones are skipped.
func merge(home string, paths []string) (config, error) {
	cfg := config{Libraries: map[string]string{}, Apps: map[string]app{}}
	for _, path := range paths {
		if rest, ok := strings.CutPrefix(path, "~/"); ok {
			path = filepath.Join(home, rest)
		}
		raw, err := os.ReadFile(path)
		if os.IsNotExist(err) {
			continue
		}
		if err != nil {
			return cfg, err
		}
		var list config
		if err := json.Unmarshal(raw, &list); err != nil {
			return cfg, fmt.Errorf("%s: %w", path, err)
		}
		for name, p := range list.Libraries {
			cfg.Libraries[name] = p
		}
		for id, a := range list.Apps {
			cfg.Apps[id] = a
		}
	}
	return cfg, nil
}

func run(configPaths []string, restart bool) error {
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	cfg, err := merge(home, configPaths)
	if err != nil {
		return err
	}
	steam := filepath.Join(home, ".local/share/Steam")
	foldersPath := filepath.Join(steam, "steamapps/libraryfolders.vdf")
	if !exists(foldersPath) {
		fmt.Println("Steam has not run for this user yet; nothing to do.")
		return nil
	}
	libraries := map[string]string{"local": steam}
	for name, path := range cfg.Libraries {
		libraries[name] = path
	}

	// Look first (reading is fine while Steam runs): nothing to do, no waiting.
	p, err := makePlan(foldersPath, cfg, libraries)
	if err != nil {
		return err
	}
	relaunch := false
	if !p.empty() && processRunning("steam", "steamwebhelper") {
		if restart {
			for processRunning("reaper") { // a game is running
				time.Sleep(10 * time.Second)
			}
			fmt.Println("closing Steam to queue new games")
			if err := steamCommand("-shutdown").Run(); err != nil {
				return fmt.Errorf("closing Steam: %w", err)
			}
			relaunch = true
		} else {
			fmt.Println("waiting for Steam to exit")
		}
		for processRunning("steam", "steamwebhelper") {
			time.Sleep(5 * time.Second)
		}
		// Steam rewrites its files on exit
		if p, err = makePlan(foldersPath, cfg, libraries); err != nil {
			return err
		}
	}
	if err := p.apply(foldersPath, steam, cfg, libraries); err != nil {
		return err
	}

	for _, appid := range p.unlisted(cfg) {
		fmt.Println("installed but not configured:", appid)
	}
	if relaunch {
		// in the user's systemd manager, so it outlives this service and gets
		// the desktop session's environment
		fmt.Println("starting Steam again")
		launch := append([]string{"--user", "--collect", "--slice=app.slice", "--"}, steamCommand("-silent").Args...)
		cmd := exec.Command("systemd-run", launch...)
		cmd.Env = steamCommand().Env
		return cmd.Run()
	}
	return nil
}

// plan is what a run changes: libraries to register and games to queue.
type plan struct {
	folders   *node
	register  []string // library names
	queue     []string // app ids
	installed map[string]bool
}

func (p plan) empty() bool { return len(p.register) == 0 && len(p.queue) == 0 }

func makePlan(foldersPath string, cfg config, libraries map[string]string) (plan, error) {
	folders, err := load(foldersPath)
	if err != nil {
		return plan{}, err
	}
	entries := folders.get("libraryfolders")
	if entries == nil {
		return plan{}, fmt.Errorf("%s: no libraryfolders", foldersPath)
	}
	p := plan{folders: folders, installed: map[string]bool{}}

	paths := map[string]bool{}
	for _, entry := range entries.children {
		if path := entry.get("path"); path != nil {
			paths[path.value] = true
		}
	}
	for _, name := range sortedKeys(cfg.Libraries) {
		if !paths[cfg.Libraries[name]] {
			p.register = append(p.register, name)
		}
	}
	for _, path := range libraries {
		paths[path] = true
	}

	manifest := regexp.MustCompile(`^appmanifest_(\d+)\.acf$`)
	for path := range paths {
		files, _ := os.ReadDir(filepath.Join(path, "steamapps"))
		for _, f := range files {
			if m := manifest.FindStringSubmatch(f.Name()); m != nil {
				p.installed[m[1]] = true
			}
		}
	}
	for _, appid := range sortedKeys(cfg.Apps) {
		if !p.installed[appid] {
			p.queue = append(p.queue, appid)
		}
	}
	return p, nil
}

func (p plan) apply(foldersPath, steam string, cfg config, libraries map[string]string) error {
	if len(p.register) > 0 {
		entries := p.folders.get("libraryfolders")
		for _, name := range p.register {
			if _, err := register(entries, cfg.Libraries[name]); err != nil {
				return err
			}
			fmt.Printf("registered library %s: %s\n", name, cfg.Libraries[name])
		}
		if err := save(foldersPath, p.folders); err != nil {
			return err
		}
		// newer clients keep a copy here and read it too
		if copyPath := filepath.Join(steam, "config/libraryfolders.vdf"); exists(copyPath) {
			if err := save(copyPath, p.folders); err != nil {
				return err
			}
		}
	}

	invalid := regexp.MustCompile(`[<>:"/\\|?*]`)
	for _, appid := range p.queue {
		game := cfg.Apps[appid]
		library, ok := libraries[game.Library]
		if !ok { // e.g. "shared" on a machine without a shared library
			fmt.Printf("%s (%s): no %s library here, using local\n", game.Name, appid, game.Library)
			library, game.Library = steam, "local"
		}
		path := filepath.Join(library, "steamapps", "appmanifest_"+appid+".acf")
		if exists(path) { // never touch an existing install
			continue
		}
		if err := os.MkdirAll(filepath.Dir(path), 0o775); err != nil {
			return err
		}
		stub := &node{children: []*node{{key: "AppState", children: []*node{
			{key: "appid", value: appid},
			{key: "Universe", value: "1"},
			{key: "name", value: game.Name},
			{key: "StateFlags", value: queuedDownload},
			{key: "installdir", value: strings.TrimSpace(invalid.ReplaceAllString(game.Name, ""))},
		}}}}
		if err := save(path, stub); err != nil {
			return err
		}
		fmt.Printf("queued %s (%s) in %s\n", game.Name, appid, game.Library)
	}
	return nil
}

func (p plan) unlisted(cfg config) []string {
	var ids []string
	for appid := range p.installed {
		if _, ok := cfg.Apps[appid]; !ok {
			ids = append(ids, appid)
		}
	}
	sort.Slice(ids, func(i, j int) bool {
		a, _ := strconv.Atoi(ids[i])
		b, _ := strconv.Atoi(ids[j])
		return a < b
	})
	return ids
}

// steamCommand runs the steam launcher; outside a session (system service)
// it still finds the user's runtime directory.
func steamCommand(args ...string) *exec.Cmd {
	path, err := exec.LookPath("steam")
	if err != nil {
		path = "/run/current-system/sw/bin/steam"
	}
	cmd := exec.Command(path, args...)
	cmd.Env = os.Environ()
	if os.Getenv("XDG_RUNTIME_DIR") == "" {
		cmd.Env = append(cmd.Env, fmt.Sprintf("XDG_RUNTIME_DIR=/run/user/%d", os.Getuid()))
	}
	return cmd
}

// register adds a library to libraryfolders.vdf unless it is there already.
func register(entries *node, path string) (bool, error) {
	next := 0
	for _, entry := range entries.children {
		if p := entry.get("path"); p != nil && p.value == path {
			return false, nil
		}
		if n, err := strconv.Atoi(entry.key); err == nil && n >= next {
			next = n + 1
		}
	}
	contentid, err := libraryContentID(path)
	if err != nil {
		return false, err
	}
	entries.children = append(entries.children, &node{key: strconv.Itoa(next), children: []*node{
		{key: "path", value: path},
		{key: "label", value: ""},
		{key: "contentid", value: contentid},
		{key: "totalsize", value: "0"},
		{key: "update_clean_bytes_tally", value: "0"},
		{key: "time_last_update_verified", value: "0"},
		{key: "apps", children: []*node{}},
	}})
	return true, nil
}

// libraryContentID is Steam's id for a library, kept in <library>/libraryfolder.vdf.
func libraryContentID(path string) (string, error) {
	marker := filepath.Join(path, "libraryfolder.vdf")
	if exists(marker) {
		data, err := load(marker)
		if err != nil {
			return "", err
		}
		if id := data.get("libraryfolder").get("contentid"); id != nil {
			return id.value, nil
		}
	}
	n, err := rand.Int(rand.Reader, big.NewInt(1<<62))
	if err != nil {
		return "", err
	}
	if err := os.MkdirAll(filepath.Join(path, "steamapps"), 0o775); err != nil {
		return "", err
	}
	id := n.String()
	return id, save(marker, &node{children: []*node{{key: "libraryfolder", children: []*node{
		{key: "contentid", value: id},
		{key: "label", value: ""},
	}}}})
}

// processRunning reports whether one of this user's processes has one of the names.
func processRunning(names ...string) bool {
	uid := os.Getuid()
	procs, _ := os.ReadDir("/proc")
	for _, p := range procs {
		if _, err := strconv.Atoi(p.Name()); err != nil {
			continue
		}
		info, err := p.Info()
		if err != nil {
			continue
		}
		if stat, ok := info.Sys().(*syscall.Stat_t); !ok || int(stat.Uid) != uid {
			continue
		}
		comm, _ := os.ReadFile(filepath.Join("/proc", p.Name(), "comm"))
		for _, name := range names {
			if strings.TrimSpace(string(comm)) == name {
				return true
			}
		}
	}
	return false
}

func exists(path string) bool {
	_, err := os.Stat(path)
	return err == nil
}

func sortedKeys[V any](m map[string]V) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}

// node is a VDF (Valve KeyValues) entry: a string value, or children in order.
type node struct {
	key      string
	value    string
	children []*node // nil for a string value
}

func (n *node) get(key string) *node {
	if n == nil {
		return nil
	}
	for _, c := range n.children {
		if c.key == key {
			return c
		}
	}
	return nil
}

func load(path string) (*node, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	root := &node{children: []*node{}}
	if err := parse(bufio.NewReader(f), root, true); err != nil {
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	return root, nil
}

// parse reads entries into parent until its closing brace (or EOF at top level).
func parse(r *bufio.Reader, parent *node, top bool) error {
	for {
		key, err := token(r)
		if err == io.EOF && top {
			return nil
		}
		if err != nil {
			return err
		}
		if key == "}" {
			if top {
				return fmt.Errorf("unexpected }")
			}
			return nil
		}
		value, err := token(r)
		if err != nil {
			return err
		}
		if value == "{" {
			child := &node{key: key, children: []*node{}}
			if err := parse(r, child, false); err != nil {
				return err
			}
			parent.children = append(parent.children, child)
		} else {
			parent.children = append(parent.children, &node{key: key, value: value})
		}
	}
}

// token returns the next quoted or bare string, or a brace; skips // comments.
func token(r *bufio.Reader) (string, error) {
	for {
		c, err := r.ReadByte()
		if err != nil {
			return "", err
		}
		switch {
		case c == ' ' || c == '\t' || c == '\n' || c == '\r':
		case c == '{' || c == '}':
			return string(c), nil
		case c == '/':
			if next, _ := r.Peek(1); len(next) == 1 && next[0] == '/' {
				if _, err := r.ReadString('\n'); err != nil && err != io.EOF {
					return "", err
				}
				continue
			}
			return bare(r, c)
		case c == '"':
			var b strings.Builder
			for {
				c, err := r.ReadByte()
				if err != nil {
					return "", err
				}
				if c == '"' {
					return b.String(), nil
				}
				if c == '\\' {
					if c, err = r.ReadByte(); err != nil {
						return "", err
					}
					switch c {
					case 'n':
						c = '\n'
					case 't':
						c = '\t'
					}
				}
				b.WriteByte(c)
			}
		default:
			return bare(r, c)
		}
	}
}

func bare(r *bufio.Reader, first byte) (string, error) {
	b := strings.Builder{}
	b.WriteByte(first)
	for {
		next, err := r.Peek(1)
		if err != nil || strings.ContainsRune(" \t\r\n{}\"", rune(next[0])) {
			return b.String(), nil
		}
		c, _ := r.ReadByte()
		b.WriteByte(c)
	}
}

// save writes atomically, in Steam's own layout (tabs, quoted strings).
func save(path string, root *node) error {
	var b strings.Builder
	var write func(nodes []*node, depth int)
	write = func(nodes []*node, depth int) {
		indent := strings.Repeat("\t", depth)
		for _, n := range nodes {
			if n.children == nil {
				fmt.Fprintf(&b, "%s%s\t\t%s\n", indent, quote(n.key), quote(n.value))
				continue
			}
			fmt.Fprintf(&b, "%s%s\n%s{\n", indent, quote(n.key), indent)
			write(n.children, depth+1)
			fmt.Fprintf(&b, "%s}\n", indent)
		}
	}
	write(root.children, 0)
	tmp := path + ".steam-library-sync"
	if err := os.WriteFile(tmp, []byte(b.String()), 0o664); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func quote(s string) string {
	return `"` + strings.NewReplacer(`\`, `\\`, `"`, `\"`).Replace(s) + `"`
}
