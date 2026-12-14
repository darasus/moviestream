package main

import (
	"fmt"
	"io/fs"
	"math"
	"os"
	"path/filepath"
	"syscall"
)

// A rename within the library leaves the inode, length and modification
// time intact. Include the root so two libraries never share state. Don't
// include the volume's device number, which can change after a remount.
func (l *Library) movieID(info fs.FileInfo, rel string) string {
	key := rel
	if stat, ok := info.Sys().(*syscall.Stat_t); ok && stat.Ino != 0 {
		key = fmt.Sprintf("%d:%d:%d", stat.Ino, info.Size(), info.ModTime().UnixNano())
	}
	return "v2-" + shortHash(l.root+"\x00"+key)
}

// Before 0.6 the relative path alone identified a movie. Reuse an old
// conversion only if the movie and its subtitle sidecars still match.
func (l *Library) migrateCache(m *Movie) {
	dir := l.cacheDir(shortHash(m.RelPath))
	if stamp, err := os.ReadFile(filepath.Join(dir, "stamp")); err == nil && string(stamp) == m.Stamp && !fileExists(l.cacheDir(m.ID)) {
		_ = os.Rename(dir, l.cacheDir(m.ID))
	}
}

// Call with l.mu held, after probing. Old progress has no library root.
// When the old cache was purged, path and runtime are the only evidence
// available. Leave ambiguous entries alone rather than guessing by name.
func (l *Library) migrateProgress(m *Movie) bool {
	old := shortHash(m.RelPath)
	p := l.progress[old]
	if p == nil || l.progress[m.ID] != nil || m.Duration <= 0 || p.Duration <= 0 || math.Abs(m.Duration-p.Duration) > 2 {
		return false
	}
	stamp, err := os.ReadFile(filepath.Join(l.cacheDir(old), "stamp"))
	if err == nil && string(stamp) != m.Stamp || err != nil && !os.IsNotExist(err) {
		return false
	}
	l.progress[m.ID] = p
	delete(l.progress, old)
	return true
}
