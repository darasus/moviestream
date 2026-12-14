package main

import (
	"log"
	"os"
	"os/exec"
	"runtime"
	"strconv"
	"sync"
	"time"
)

// Range requests can arrive in bursts. Hold one idle-sleep assertion across
// all viewers, renewed by playback progress even after the player buffers ahead.
const playbackGrace = 90 * time.Second

type activity struct {
	mu      sync.Mutex
	streams map[string]int
	recent  map[string]time.Time
	timer   *time.Timer
	release func()
}

func (a *activity) stream(id string) func() {
	a.mu.Lock()
	if a.streams == nil {
		a.streams = make(map[string]int)
	}
	a.streams[id]++
	a.touch(id)
	a.mu.Unlock()
	return func() {
		a.mu.Lock()
		defer a.mu.Unlock()
		a.streams[id]--
		if a.streams[id] == 0 {
			delete(a.streams, id)
		}
		a.touch(id)
	}
}

func (a *activity) progress(id string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.touch(id)
}

func (a *activity) busy(id string) bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.streams[id] > 0 || time.Since(a.recent[id]) < playbackGrace
}

// Caller holds mu.
func (a *activity) touch(id string) {
	if a.recent == nil {
		a.recent = make(map[string]time.Time)
	}
	a.recent[id] = time.Now()
	if a.timer == nil {
		a.release = preventSleep()
		a.timer = time.AfterFunc(playbackGrace, a.expire)
	}
}

func (a *activity) expire() {
	a.mu.Lock()
	defer a.mu.Unlock()
	next := playbackGrace
	for id, at := range a.recent {
		if left := playbackGrace - time.Since(at); left <= 0 {
			delete(a.recent, id)
		} else {
			next = min(left, next)
		}
	}
	if len(a.streams)+len(a.recent) > 0 {
		a.timer.Reset(next)
		return
	}
	a.timer = nil
	if a.release != nil {
		a.release()
		a.release = nil
	}
}

func preventSleep() func() {
	if runtime.GOOS != "darwin" {
		return nil
	}
	// -w also releases the assertion if the server exits unexpectedly.
	cmd := exec.Command("/usr/bin/caffeinate", "-i", "-w", strconv.Itoa(os.Getpid()))
	if err := cmd.Start(); err != nil {
		log.Printf("Couldn't prevent idle sleep: %v", err)
		return nil
	}
	go func() { _ = cmd.Wait() }()
	return func() { _ = cmd.Process.Kill() }
}
