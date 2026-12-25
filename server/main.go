// moviestream serves a folder of movies to the Movies app on Apple TV
// (and to any browser) on your local network.
package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// serviceType is the Bonjour service the TV app looks for.
const serviceType = "_moviestream._tcp"

func main() {
	log.SetFlags(log.Ltime)

	port := flag.Int("port", 8765, "port to listen on")
	cache := flag.String("cache", defaultCacheDir(), "folder for converted copies, thumbnails and TMDB pictures")
	data := flag.String("data", defaultDataDir(), "folder for watch progress")
	name := flag.String("name", defaultName(), "server name shown on the TV")
	prepareAll := flag.Bool("prepare-all", true,
		"convert every file Apple TV can't play as is, in the background, once it has stopped changing for a minute; "+
			"with -prepare-all=false, a file is converted the first time it's opened")
	loopback := flag.Bool("loopback", false, "serve only this computer and disable network discovery")
	announce := flag.Bool("advertise", true, "announce this library over Bonjour")
	reportReady := flag.Bool("report-ready", false, "print the bound port and local addresses to stdout when ready")
	stopWithStdin := flag.Bool("stop-with-stdin", false,
		"shut down when standard input closes (used by the desktop app, so the server never outlives it)")
	flag.Usage = func() {
		fmt.Fprintf(os.Stderr, "Usage: moviestream [flags] <movies folder>\n\nFlags:\n")
		flag.PrintDefaults()
	}
	flag.Parse()
	if flag.NArg() != 1 {
		flag.Usage()
		os.Exit(2)
	}

	root, err := filepath.Abs(flag.Arg(0))
	if err != nil {
		log.Fatal(err)
	}
	if fi, err := os.Stat(root); err != nil || !fi.IsDir() {
		log.Fatalf("%s is not a folder", root)
	}
	for _, tool := range []string{"ffmpeg", "ffprobe"} {
		if _, err := exec.LookPath(tool); err != nil {
			log.Fatalf("%s not found. Install FFmpeg and add its bin directory to PATH", tool)
		}
	}
	for _, dir := range []string{*cache, *data} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			log.Fatal(err)
		}
	}

	host := ""
	if *loopback {
		host = "127.0.0.1"
	}
	ln, err := net.Listen("tcp", net.JoinHostPort(host, strconv.Itoa(*port)))
	if err != nil {
		log.Fatalf("can't listen on port %d: %v", *port, err)
	}
	*port = ln.Addr().(*net.TCPAddr).Port
	tmdb := NewTMDB(tmdbToken(), *cache)
	if !tmdb.Enabled() {
		log.Printf("No TMDB key in this build: movies keep the titles in their file names, with no covers or descriptions")
	}
	lib := NewLibrary(root, *cache, *data, *prepareAll, tmdb)
	log.Printf("Scanning %s …", root)
	lib.Scan()
	go lib.RescanEvery(30 * time.Second)
	go lib.PrepareWorker()
	go lib.MetaWorker()

	stopAdvertising := func() {}
	ips := []string{host}
	if !*loopback {
		if *announce {
			stopAdvertising = advertise(*name, *port)
		}
		ips = localIPv4s()
	}

	sig := make(chan os.Signal, 1)
	signal.Notify(sig, os.Interrupt, syscall.SIGTERM)
	if *stopWithStdin {
		// If the app dies, its end of our log pipe closes too; don't let a log line kill us
		// before we've stopped Bonjour and ffmpeg.
		signal.Ignore(syscall.SIGPIPE)
		go func() {
			_, _ = io.Copy(io.Discard, os.Stdin)
			log.Printf("The app that started this server has quit; stopping.")
			sig <- os.Interrupt
		}()
	}
	go func() {
		<-sig
		stopAdvertising()
		lib.StopPreparing()
		os.Exit(0)
	}()

	log.Printf("%q is serving %d movies", *name, lib.Count())
	if *reportReady {
		fmt.Println(strconv.Itoa(*port) + " " + strings.Join(ips, " "))
	}
	for _, ip := range ips {
		log.Printf("  In a browser: http://%s:%d", ip, *port)
	}

	if err := http.Serve(ln, newHandler(lib, *name)); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Fatal(err)
	}
}

func defaultCacheDir() string {
	d, err := os.UserCacheDir()
	if err != nil {
		d = os.TempDir()
	}
	return filepath.Join(d, "moviestream")
}

func defaultDataDir() string {
	d, err := os.UserConfigDir() // ~/Library/Application Support on a Mac
	if err != nil {
		d = os.TempDir()
	}
	return filepath.Join(d, "moviestream")
}

func defaultName() string {
	if out, err := exec.Command("scutil", "--get", "ComputerName").Output(); err == nil {
		if n := strings.TrimSpace(string(out)); n != "" {
			return n
		}
	}
	h, _ := os.Hostname()
	if h = strings.TrimSuffix(h, ".local"); h == "" {
		h = "Movies"
	}
	return h
}

// advertise announces the server over Bonjour using macOS's dns-sd tool,
// so the TV app can find it without typing an address.
func advertise(name string, port int) (stop func()) {
	if _, err := exec.LookPath("dns-sd"); err != nil {
		log.Printf("dns-sd not found: enter the server address manually on your devices")
		return func() {}
	}
	cmd := exec.Command("dns-sd", "-R", name, serviceType, "local", strconv.Itoa(port), "path=/")
	if err := cmd.Start(); err != nil {
		log.Printf("couldn't announce the server over Bonjour: %v", err)
		return func() {}
	}
	return func() { _ = cmd.Process.Kill() }
}

func localIPv4s() []string {
	var ips []string
	ifaces, _ := net.Interfaces()
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, _ := iface.Addrs()
		for _, a := range addrs {
			if ipn, ok := a.(*net.IPNet); ok {
				if ip := ipn.IP.To4(); ip != nil && !ip.IsLinkLocalUnicast() {
					ips = append(ips, ip.String())
				}
			}
		}
	}
	return ips
}

// builtInTMDBToken is MovieStream's own TMDB key, set when a release is built:
//
//	go build -ldflags "-X main.builtInTMDBToken=$TMDB_TOKEN"
//
// so every copy looks movies up without asking anyone for a key.
var builtInTMDBToken string

// tmdbToken is the TMDB_TOKEN environment variable when it's set (to try another key, or for
// builds without one), otherwise the built-in key. It's never a flag, so it doesn't show in
// the process list.
func tmdbToken() string {
	if token := strings.TrimSpace(os.Getenv("TMDB_TOKEN")); token != "" {
		return token
	}
	return builtInTMDBToken
}
