//go:build !windows

package main

import (
	"io/fs"
	"syscall"
)

func fileID(info fs.FileInfo, _ string) uint64 {
	if stat, ok := info.Sys().(*syscall.Stat_t); ok {
		return uint64(stat.Ino)
	}
	return 0
}
