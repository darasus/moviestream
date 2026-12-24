package main

import (
	"bufio"
	"errors"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"
)

// Prepare puts a movie at the front of the conversion queue.
func (l *Library) Prepare(id string) (MovieView, error) {
	l.mu.Lock()
	failed := l.movies[id]
	reprobe := failed != nil && failed.Status == StatusFailed && (failed.Probe == nil || failed.Probe.video() == nil)
	l.mu.Unlock()
	if reprobe {
		l.scan(id)
	}

	l.mu.Lock()
	defer l.mu.Unlock()
	m, ok := l.movies[id]
	if !ok {
		return MovieView{}, errNotFound
	}
	switch m.Status {
	case StatusNeedsPrep, StatusFailed:
		if m.Probe == nil || m.Probe.video() == nil {
			break // nothing ffmpeg can do
		}
		m.Status, m.Err, m.Progress = StatusQueued, "", 0
		fallthrough
	case StatusQueued:
		m.Requested = true
		q := []string{id}
		for _, other := range l.queue {
			if other != id {
				q = append(q, other)
			}
		}
		l.queue = q
		l.numberQueue()
		l.signal()
	}
	return l.view(m), nil
}

// Call with l.mu held, after changing queue order.
func (l *Library) numberQueue() {
	for i, id := range l.queue {
		if m := l.movies[id]; m != nil {
			m.QueuePosition = i + 1
		}
	}
}

// PrepareWorker converts queued movies one at a time.
func (l *Library) PrepareWorker() {
	for {
		if m := l.nextQueued(); m != nil {
			l.prepare(m)
		} else {
			<-l.wake
		}
	}
}

func (l *Library) nextQueued() *Movie {
	l.mu.Lock()
	defer l.mu.Unlock()
	for len(l.queue) > 0 {
		id := l.queue[0]
		l.queue = l.queue[1:]
		if m, ok := l.movies[id]; ok && m.Status == StatusQueued {
			l.numberQueue()
			m.Requested = false
			m.Started = time.Now()
			m.Status, m.Progress = StatusPreparing, 0
			return m
		}
	}
	return nil
}

func (l *Library) prepare(m *Movie) {
	dir := l.cacheDir(m.ID)
	final := filepath.Join(dir, "movie.mp4")
	partial := filepath.Join(dir, "movie.partial.mp4")
	start := time.Now()
	log.Printf("Preparing %q: %s", m.Title, describePlan(m))

	hardware := runtime.GOOS == "darwin"
	err := l.runFFmpeg(m, prepareArgs(m, partial, !hardware))
	if err != nil && hardware && needsVideoTranscode(m.Probe.video()) && !l.replaced(m) {
		log.Printf("Hardware video encoder failed (%v); trying the software one", err)
		l.mu.Lock()
		m.Progress, m.Started = 0, time.Now()
		l.mu.Unlock()
		err = l.runFFmpeg(m, prepareArgs(m, partial, true))
	}
	l.mu.Lock()
	if l.movies[m.ID] != m {
		l.mu.Unlock()
		// The file changed or went away meanwhile; the next scan converts the new version.
		_ = os.Remove(partial)
		log.Printf("Stopped preparing %q: the file changed", m.Title)
		return
	}
	if err == nil {
		err = os.Rename(partial, final)
	}

	if err != nil {
		_ = os.Remove(partial)
		m.Status, m.Err = StatusFailed, "Conversion failed. Check free disk space and the file, then try again. See the Mac server log for details."
		if strings.Contains(strings.ToLower(err.Error()), "no space left") {
			m.Err = "Not enough disk space. Clear converted copies in Settings on the Mac and try again."
		}
	} else {
		m.Status, m.Progress = StatusReady, 1
	}
	l.mu.Unlock()

	if err != nil {
		log.Printf("Couldn't prepare %q: %v", m.Title, err)
	} else {
		log.Printf("Ready: %q (took %s)", m.Title, time.Since(start).Round(time.Second))
	}
}

// replaced reports whether the library no longer holds this version of the movie.
func (l *Library) replaced(m *Movie) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.movies[m.ID] != m
}

func (l *Library) runFFmpeg(m *Movie, args []string) error {
	cmd := exec.Command("ffmpeg", args...)
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	var stderr strings.Builder
	cmd.Stderr = &stderr
	if err := cmd.Start(); err != nil {
		return err
	}
	l.mu.Lock()
	l.current = cmd
	l.mu.Unlock()

	// With -progress, ffmpeg prints "key=value" lines, including how far it got.
	sc := bufio.NewScanner(stdout)
	for sc.Scan() {
		k, v, _ := strings.Cut(sc.Text(), "=")
		if k != "out_time_us" || m.Duration <= 0 {
			continue
		}
		if us, err := strconv.ParseFloat(v, 64); err == nil {
			p := min(max(us/1e6/m.Duration, 0), 0.99)
			l.mu.Lock()
			m.Progress = p
			l.mu.Unlock()
		}
	}
	err = cmd.Wait()

	l.mu.Lock()
	l.current = nil
	l.mu.Unlock()
	if err != nil {
		lines := strings.Split(strings.TrimSpace(stderr.String()), "\n")
		if msg := strings.TrimSpace(lines[len(lines)-1]); msg != "" {
			return errors.New(msg)
		}
		return err
	}
	return nil
}

// StopPreparing stops a conversion in progress (when the server shuts down).
func (l *Library) StopPreparing() {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.current != nil && l.current.Process != nil {
		_ = l.current.Process.Kill()
	}
}
