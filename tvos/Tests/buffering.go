// Run a muted AVPlayer against a local movie at a shared bandwidth limit.
// See docs/development.md. Only a loopback listener is opened.
package main

import (
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"sync"
	"time"
)

type link struct {
	mu     sync.Mutex
	resume time.Time
}

type limitedWriter struct {
	http.ResponseWriter
	link *link
}

func (w limitedWriter) Write(b []byte) (int, error) {
	// All parallel requests draw from the same 8 MiB/s budget.
	w.link.mu.Lock()
	time.Sleep(time.Until(w.link.resume))
	time.Sleep(time.Second * time.Duration(len(b)) / (8 << 20))
	w.link.mu.Unlock()
	return w.ResponseWriter.Write(b)
}

func main() {
	if len(os.Args) != 3 && !(len(os.Args) == 4 && os.Args[3] == "--scan") {
		log.Fatal("usage: go run tvos/Tests/buffering.go <test-playback> <movie.mp4> [--scan]")
	}
	network := &link{}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/movie.mp4":
			http.ServeFile(limitedWriter{w, network}, r, os.Args[2])
		case "/movie.mp4/interrupt":
			network.mu.Lock()
			network.resume = time.Now().Add(16 * time.Second)
			network.mu.Unlock()
			w.WriteHeader(http.StatusNoContent)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	args := append([]string{server.URL + "/movie.mp4", "--outage"}, os.Args[3:]...)
	cmd := exec.Command(os.Args[1], args...)
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		log.Fatal(err)
	}
}
