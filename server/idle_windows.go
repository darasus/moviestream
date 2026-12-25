package main

import (
	"log"
	"runtime"
	"syscall"
)

var setExecutionState = syscall.NewLazyDLL("kernel32.dll").NewProc("SetThreadExecutionState")

// This Windows assertion belongs to the calling thread. Keep that thread
// parked until the final viewer's playback grace period ends.
func preventSleep() func() {
	const continuous, systemRequired = 0x80000000, 0x1
	done := make(chan struct{})
	go func() {
		runtime.LockOSThread()
		defer runtime.UnlockOSThread()
		if previous, _, _ := setExecutionState.Call(continuous | systemRequired); previous == 0 {
			log.Print("Unable to keep this PC awake during playback")
			return
		}
		<-done
		setExecutionState.Call(continuous)
	}()
	return func() { close(done) }
}
