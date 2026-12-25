//go:build !windows

package main

import (
	"log"
	"os"
	"os/exec"
	"runtime"
	"strconv"
)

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
