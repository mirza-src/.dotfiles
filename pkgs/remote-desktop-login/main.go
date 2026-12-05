// Login page in front of Guacamole (modules/nixos/remote-desktop).
//
// Signs people in with their Linux password (PAM), or on the tailnet by their
// Tailscale identity alone, then hands Guacamole a signed, short-lived login
// (guacamole-auth-json) whose RDP password is a one-time token. xrdp's PAM
// accepts that token once (the token check in remote-desktop.nix), so the
// real password never leaves this process.
//
// Runs as root (PAM for other users, tailscaled's whois) on a unix socket only
// Caddy can reach. Caddy sets X-Remote-Client (the client's address) and, on
// the tailnet site only, X-Remote-Tailnet; it overwrites both, so clients
// can't forge them. Connections from this machine itself never count as a
// Tailscale identity (its node belongs to its owner, not to whoever is
// logged in locally).
package main

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"html/template"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"os/user"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/msteinert/pam/v2"
)

type config struct {
	Title            string `json:"title"`
	KeyFile          string `json:"keyFile"`
	TokenDir         string `json:"tokenDir"`
	Socket           string `json:"socket"`
	SocketGroup      string `json:"socketGroup"`
	TailscaledSocket string `json:"tailscaledSocket"`
	PAMService       string `json:"pamService"`
	GuacamolePath    string `json:"guacamolePath"`
	Users            map[string]struct {
		TailscaleLogin *string `json:"tailscaleLogin"`
	} `json:"users"`
	Connections map[string]map[string]string `json:"connections"`
}

var (
	cfg    config
	key    []byte
	logins = map[string]string{} // Tailscale login name -> Linux user
	tsapi  *http.Client

	tailnet = []netip.Prefix{
		netip.MustParsePrefix("100.64.0.0/10"),
		netip.MustParsePrefix("fd7a:115c:a1e0::/48"),
	}
)

// Failed password logins per client address: at most 5 per 10 minutes.
const (
	window      = 10 * time.Minute
	maxFailures = 5
)

var (
	failuresMu sync.Mutex
	failures   = map[string][]time.Time{}
)

func throttled(client string) bool {
	failuresMu.Lock()
	defer failuresMu.Unlock()
	recent := slices.DeleteFunc(failures[client], func(t time.Time) bool {
		return time.Since(t) >= window
	})
	if len(recent) == 0 {
		delete(failures, client)
	} else {
		failures[client] = recent
	}
	return len(recent) >= maxFailures
}

func recordFailure(client string) {
	failuresMu.Lock()
	defer failuresMu.Unlock()
	failures[client] = append(failures[client], time.Now())
}

// localapi GETs tailscaled's local API; nil on any failure.
func localapi(path string, into any) bool {
	resp, err := tsapi.Get("http://local-tailscaled.sock/localapi/v0/" + path)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	return resp.StatusCode == http.StatusOK && json.NewDecoder(resp.Body).Decode(into) == nil
}

// tailnetUser is the listed Linux user behind a tailnet address, if any.
func tailnetUser(client string) string {
	ip, err := netip.ParseAddr(client)
	if err != nil {
		return ""
	}
	ip = ip.Unmap()
	if !slices.ContainsFunc(tailnet, func(p netip.Prefix) bool { return p.Contains(ip) }) {
		return ""
	}
	var status struct {
		Self struct{ TailscaleIPs []string }
	}
	if !localapi("status", &status) || slices.Contains(status.Self.TailscaleIPs, ip.String()) {
		return "" // this machine: anyone logged in here
	}
	var whois struct {
		UserProfile struct{ LoginName string }
	}
	addr := netip.AddrPortFrom(ip, 0).String()
	if !localapi("whois?addr="+url.QueryEscape(addr), &whois) {
		return ""
	}
	return logins[whois.UserProfile.LoginName]
}

// guacamoleData is a guacamole-auth-json login: HMAC-SHA256 signature +
// JSON, AES-128-CBC with a zero IV, base64.
func guacamoleData(user, token string) (string, error) {
	type connection struct {
		Protocol   string            `json:"protocol"`
		Parameters map[string]string `json:"parameters"`
	}
	conns := map[string]connection{}
	for name, params := range cfg.Connections {
		p := map[string]string{}
		for k, v := range params {
			p[k] = v
		}
		p["username"], p["password"] = user, token
		conns[name] = connection{"rdp", p}
	}
	payload, err := json.Marshal(struct {
		Username    string                `json:"username"`
		Expires     int64                 `json:"expires"`
		Connections map[string]connection `json:"connections"`
	}{user, time.Now().Add(time.Minute).UnixMilli(), conns})
	if err != nil {
		return "", err
	}

	mac := hmac.New(sha256.New, key)
	mac.Write(payload)
	signed := append(mac.Sum(nil), payload...)

	pad := aes.BlockSize - len(signed)%aes.BlockSize
	signed = append(signed, bytes.Repeat([]byte{byte(pad)}, pad)...)
	block, err := aes.NewCipher(key)
	if err != nil {
		return "", err
	}
	cipher.NewCBCEncrypter(block, make([]byte, aes.BlockSize)).CryptBlocks(signed, signed)
	return base64.StdEncoding.EncodeToString(signed), nil
}

// issue writes a one-time xrdp password for user and returns the Guacamole
// URL that uses it.
func issue(user string) (string, error) {
	raw := make([]byte, 32)
	rand.Read(raw)
	token := base64.RawURLEncoding.EncodeToString(raw)
	if err := os.WriteFile(filepath.Join(cfg.TokenDir, user), []byte(token), 0o600); err != nil {
		return "", err
	}
	data, err := guacamoleData(user, token)
	if err != nil {
		return "", err
	}
	return cfg.GuacamolePath + "?data=" + url.QueryEscape(data), nil
}

// authenticate checks a Linux password and the account rules (the group
// check) of the PAM service.
func authenticate(user, password string) bool {
	tx, err := pam.StartFunc(cfg.PAMService, user, func(s pam.Style, _ string) (string, error) {
		if s == pam.PromptEchoOff {
			return password, nil
		}
		return "", nil
	})
	if err != nil {
		return false
	}
	defer tx.End()
	return tx.Authenticate(0) == nil &&
		tx.AcctMgmt(0) == nil &&
		tx.SetCred(pam.ReinitializeCred) == nil
}

var page = template.Must(template.New("page").Parse(`<!doctype html>
<html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>{{.Title}}</title>
<style>
body{font-family:system-ui,sans-serif;display:grid;place-items:center;min-height:100vh;margin:0;background:#1e1e2e;color:#cdd6f4}
form{display:grid;gap:.75rem;width:min(20rem,90vw)}
input,button{font:inherit;padding:.6rem;border-radius:.4rem;border:1px solid #45475a;background:#313244;color:inherit}
button{background:#89b4fa;color:#1e1e2e;border:0;cursor:pointer}
p{margin:0;color:#f38ba8}
</style></head><body>
<form method="post">
<h1>{{.Title}}</h1>
{{if .Error}}<p>{{.Error}}</p>{{end}}
<input name="username" placeholder="Username" autocomplete="username" required autofocus>
<input name="password" type="password" placeholder="Password" autocomplete="current-password" required>
<button>Sign in</button>
</form></body></html>`))

func showPage(w http.ResponseWriter, status int, errMsg string) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	page.Execute(w, struct{ Title, Error string }{cfg.Title, errMsg})
}

func redirectTo(w http.ResponseWriter, r *http.Request, user string) {
	location, err := issue(user)
	if err != nil {
		log.Printf("issuing a login for %s: %v", user, err)
		http.Error(w, "internal error", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	http.Redirect(w, r, location, http.StatusSeeOther)
}

// clientAddr is the client's address as Caddy reports it. Funnel's site
// passes on X-Forwarded-For: the last entry is tailscaled's (the real
// client); only used for throttling there.
func clientAddr(r *http.Request) string {
	parts := strings.Split(r.Header.Get("X-Remote-Client"), ",")
	return strings.TrimSpace(parts[len(parts)-1])
}

func handle(w http.ResponseWriter, r *http.Request) {
	client := clientAddr(r)
	switch r.Method {
	case http.MethodGet:
		if r.Header.Get("X-Remote-Tailnet") == "1" {
			if user := tailnetUser(client); user != "" {
				log.Printf("%s: tailnet login: %s", client, user)
				redirectTo(w, r, user)
				return
			}
		}
		showPage(w, http.StatusOK, "")

	case http.MethodPost:
		body, _ := io.ReadAll(io.LimitReader(r.Body, 4096))
		form, _ := url.ParseQuery(string(body))
		user := strings.TrimSpace(form.Get("username"))
		password := form.Get("password")
		// Per client and account: one noisy client can't lock out others.
		key := client + "|" + user
		if throttled(key) {
			showPage(w, http.StatusTooManyRequests, "Too many attempts, try again later.")
			return
		}
		if _, listed := cfg.Users[user]; listed && authenticate(user, password) {
			log.Printf("%s: password login: %s", client, user)
			redirectTo(w, r, user)
			return
		}
		recordFailure(key)
		log.Printf("%s: failed login: %q", client, user)
		time.Sleep(time.Second)
		showPage(w, http.StatusUnauthorized, "Wrong username or password.")

	default:
		w.Header().Set("Allow", "GET, POST")
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
	}
}

func load(path string) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	if err := json.Unmarshal(data, &cfg); err != nil {
		return err
	}
	hexKey, err := os.ReadFile(cfg.KeyFile)
	if err != nil {
		return err
	}
	if key, err = hex.DecodeString(strings.TrimSpace(string(hexKey))); err != nil {
		return err
	}
	if len(key) != 16 {
		return errors.New("key must be 16 bytes (AES-128)")
	}
	for name, u := range cfg.Users {
		if u.TailscaleLogin != nil && *u.TailscaleLogin != "" {
			logins[*u.TailscaleLogin] = name
		}
	}
	tsapi = &http.Client{
		Timeout: 5 * time.Second,
		Transport: &http.Transport{
			DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
				return (&net.Dialer{}).DialContext(ctx, "unix", cfg.TailscaledSocket)
			},
		},
	}
	return nil
}

func listen() (net.Listener, error) {
	os.Remove(cfg.Socket)
	ln, err := net.Listen("unix", cfg.Socket)
	if err != nil {
		return nil, err
	}
	group, err := user.LookupGroup(cfg.SocketGroup)
	if err != nil {
		return nil, err
	}
	gid, _ := strconv.Atoi(group.Gid)
	if err := os.Chown(cfg.Socket, 0, gid); err != nil {
		return nil, err
	}
	return ln, os.Chmod(cfg.Socket, 0o660)
}

func main() {
	log.SetFlags(0) // journald adds timestamps
	if len(os.Args) != 2 {
		log.Fatal("usage: remote-desktop-login CONFIG.json")
	}
	if err := load(os.Args[1]); err != nil {
		log.Fatal(err)
	}
	ln, err := listen()
	if err != nil {
		log.Fatal(err)
	}
	srv := &http.Server{
		Handler:           http.HandlerFunc(handle),
		ReadHeaderTimeout: 10 * time.Second,
	}
	log.Fatal(srv.Serve(ln))
}
