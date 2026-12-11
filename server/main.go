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
	cache := flag.String("cache", defaultCacheDir(), "folder for converted copies and thumbnails")
	name := flag.String("name", defaultName(), "server name shown on the TV")
	prepareAll := flag.Bool("prepare-all", true,
		"convert every file Apple TV can't play as is, in the background, once it has stopped changing for a minute; "+
			"with -prepare-all=false, a file is converted the first time it's opened")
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
			log.Fatalf("%s not found. Install it with: brew install ffmpeg", tool)
		}
	}
	if err := os.MkdirAll(*cache, 0o755); err != nil {
		log.Fatal(err)
	}

	lib := NewLibrary(root, *cache, *prepareAll)
	log.Printf("Scanning %s …", root)
	lib.Scan()
	go lib.RescanEvery(30 * time.Second)
	go lib.PrepareWorker()

	ln, err := net.Listen("tcp", fmt.Sprintf(":%d", *port))
	if err != nil {
		log.Fatalf("can't listen on port %d: %v", *port, err)
	}
	stopAdvertising := advertise(*name, *port)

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
	for _, ip := range localIPv4s() {
		log.Printf("  In a browser: http://%s:%d", ip, *port)
	}
	log.Printf("  On Apple TV: open the Movies app; it finds this server by itself")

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
		log.Printf("dns-sd not found: the TV app won't find this server by itself; enter its address there")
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
