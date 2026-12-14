package main

import (
	"fmt"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func writeFixture(t *testing.T, path, value string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(value), 0644); err != nil {
		t.Fatal(err)
	}
}

// Simulate a previous release with a cached probe, without requiring ffmpeg.
func legacyMovie(t *testing.T, l *Library, rel string) string {
	t.Helper()
	path := filepath.Join(l.root, rel)
	writeFixture(t, path, "original")
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	id := shortHash(rel)
	dir := l.cacheDir(id)
	writeFixture(t, filepath.Join(dir, "stamp"), makeStamp(info, nil))
	writeFixture(t, filepath.Join(dir, "probe.json"), `{"format":{"format_name":"matroska","duration":"120"},"streams":[{"codec_type":"video","codec_name":"h264"}]}`)
	writeFixture(t, filepath.Join(dir, "movie.mp4"), "converted")
	return id
}

func TestMigrateRenameAndSwitchLibrary(t *testing.T) {
	root, cache, data := t.TempDir(), t.TempDir(), t.TempDir()
	open := func(folder string) *Library { return NewLibrary(folder, cache, data, true, NewTMDB("", cache)) }
	l := open(root)
	old := legacyMovie(t, l, "Movie.mkv")
	l.progress[old] = &Progress{Position: 60, Duration: 120, Watched: true}
	l.saveProgress()
	l = open(root)
	l.Scan()
	before := l.List()[0]
	if before.Position != 60 || !before.Watched || before.Status != StatusReady || before.ID == old || l.progress[old] != nil {
		t.Fatalf("migration: %+v", before)
	}
	if err := os.Rename(filepath.Join(root, "Movie.mkv"), filepath.Join(root, "Renamed.mkv")); err != nil {
		t.Fatal(err)
	}
	l.Scan()
	after := l.List()[0]
	if after.ID != before.ID || after.Position != 60 || after.File != "Renamed.mkv" || after.Status != StatusReady {
		t.Fatalf("after rename: %+v", after)
	}
	l = open(root)
	l.Scan()
	if got := l.List()[0]; got.ID != before.ID || got.Position != 60 {
		t.Fatalf("after restart: %+v", got)
	}
	other := open(t.TempDir())
	legacyMovie(t, other, "Movie.mkv")
	other.Scan()
	if got := other.List()[0]; got.ID == before.ID || got.Position != 0 || got.Watched {
		t.Fatalf("cross-library progress: %+v", got)
	}
}

func TestQueuePriorityAndETA(t *testing.T) {
	l := NewLibrary(t.TempDir(), t.TempDir(), t.TempDir(), true, nil)
	for _, id := range []string{"a", "b", "c"} {
		l.movies[id] = &Movie{ID: id, RelPath: id, Status: StatusNeedsPrep, Found: time.Now().Add(-time.Hour), Probe: probe("mkv", Stream{CodecType: "video", CodecName: "h264"})}
	}
	l.queueSettled()
	for range 2 {
		if got, err := l.Prepare("c"); err != nil || got.QueuePosition != 1 || len(l.queue) != 3 {
			t.Fatalf("prioritize: %+v %v", got, err)
		}
	}
	if got, _ := l.Get("a"); got.QueuePosition != 2 {
		t.Fatal(got)
	}
	m := l.nextQueued()
	m.Started, m.Progress = time.Now().Add(-10*time.Second), .25
	if got, _ := l.Get("c"); got.QueuePosition != 0 || got.Remaining < 29 || got.Remaining > 32 {
		t.Fatal(got)
	}
	if _, err := l.Prepare("b"); err != nil {
		t.Fatal(err)
	}
	if _, err := l.storage("on-demand"); err != nil {
		t.Fatal(err)
	}
	if l.movies["a"].Status != StatusNeedsPrep || len(l.queue) != 1 || l.queue[0] != "b" || m.Status != StatusPreparing {
		t.Fatalf("on demand: %v", l.queue)
	}
}

func TestClearUnusedCopies(t *testing.T) {
	l := NewLibrary(t.TempDir(), t.TempDir(), t.TempDir(), true, nil)
	legacyMovie(t, l, "Active.mkv")
	legacyMovie(t, l, "Unused.mkv")
	l.Scan()
	active, unused := l.List()[0], l.List()[1]
	l.playback.recent = map[string]time.Time{active.ID: time.Now()}
	if _, err := l.SetWatched(unused.ID); err != nil {
		t.Fatal(err)
	}
	orphan := filepath.Join(l.cacheDir(shortHash("gone")), "movie.partial.mp4")
	writeFixture(t, orphan, "aborted")
	writeFixture(t, filepath.Join(filepath.Dir(orphan), "stamp"), "old")
	unrelated := filepath.Join(l.cache, "other", "movie.mp4")
	writeFixture(t, unrelated, "keep")
	info, err := l.storage("")
	if err != nil || info.Copies != 3 || info.Bytes != 25 || !info.Automatic {
		t.Fatalf("storage: %+v %v", info, err)
	}
	info, err = l.storage("clear")
	if err != nil || info.Copies != 1 || info.Automatic || !fileExists(unrelated) || fileExists(orphan) {
		t.Fatalf("clear: %+v %v", info, err)
	}
	if path, _, _, _ := l.streamFile(active.ID, false); !fileExists(path) {
		t.Fatal("removed active stream")
	}
	l = NewLibrary(l.root, l.cache, l.data, true, nil)
	l.Scan()
	if got, _ := l.Get(unused.ID); got.Status != StatusNeedsPrep || !got.Watched || l.prepareAll || !fileExists(filepath.Join(l.root, unused.File)) {
		t.Fatal(got)
	}
	if _, err := l.storage("automatic"); err != nil || !l.prepareAll {
		t.Fatal("could not restore automatic preparation")
	}
}

func TestLocalMatchAndReset(t *testing.T) {
	tm, _ := fakeTMDB(t, "test")
	l := NewLibrary(t.TempDir(), t.TempDir(), t.TempDir(), true, tm)
	legacyMovie(t, l, "Wrong.mkv")
	l.Scan()
	m := l.List()[0]
	handler := newHandler(l, "Test")
	request := func(method, path, addr string, code int) string {
		t.Helper()
		req := httptest.NewRequest(method, path, nil)
		req.RemoteAddr = addr
		req.Header.Set("X-MovieStream-Desktop", "1")
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, req)
		if w.Code != code {
			t.Fatalf("%s: %d %s", path, w.Code, w.Body.String())
		}
		return w.Body.String()
	}
	const local = "127.0.0.1:8080"
	path := fmt.Sprintf("/api/movies/%s/match?tmdb=", m.ID)
	request("POST", path+"949", "192.0.2.1:5000", 403)
	request("POST", "/api/storage?action=clear", "192.0.2.1:5000", 403)
	if body := request("GET", "/api/matches?title=Heat", local, 200); !strings.Contains(body, "1995") {
		t.Fatal(body)
	}
	request("POST", path+"949", local, 200)
	l = NewLibrary(l.root, l.cache, l.data, true, tm)
	l.Scan()
	got := l.List()[0]
	if got.Title != "Heat" || got.PosterURL == "" || !got.Manual || len(l.needingMeta()) != 0 {
		t.Fatal(got)
	}
	handler = newHandler(l, "Test")
	request("POST", path+"0", local, 200)
	if got := l.List()[0]; got.Manual || got.Title != "Wrong" || fileExists(l.matchPath(m.ID)) {
		t.Fatal(got)
	}
}

func TestPlaybackGraceAndConcurrentStreams(t *testing.T) {
	var a activity
	released := false
	// Substitute a timer and release hook to avoid depending on macOS.
	a.timer = time.AfterFunc(time.Hour, func() {})
	a.release = func() { released = true }
	end1, end2 := a.stream("m"), a.stream("m")
	end1()
	a.recent["m"] = time.Now().Add(-2 * playbackGrace)
	a.expire()
	if !a.busy("m") || released {
		t.Fatal("second stream still active")
	}
	end2()
	if !a.busy("m") {
		t.Fatal("range grace missing")
	}
	a.recent["m"] = time.Now().Add(-2 * playbackGrace)
	a.timer.Stop()
	a.expire()
	if a.busy("m") || !released || a.timer != nil {
		t.Fatal("did not release assertion")
	}
}

func TestMigrationWithoutLegacyCache(t *testing.T) {
	l := NewLibrary(t.TempDir(), t.TempDir(), t.TempDir(), true, nil)
	m := &Movie{ID: "v2-test", RelPath: "Movie.mp4", Duration: 1800}
	old := shortHash(m.RelPath)
	l.progress[old] = &Progress{Position: 60, Duration: 7200}
	if l.migrateProgress(m) || l.progress[old] == nil {
		t.Fatal("unrelated movie claimed old history")
	}
	m.Duration = 7200.5
	if !l.migrateProgress(m) || l.progress[m.ID].Position != 60 {
		t.Fatal("matching movie should inherit progress")
	}
}

func TestVideoWithoutPictureCanReportFailure(t *testing.T) {
	l := NewLibrary(t.TempDir(), t.TempDir(), t.TempDir(), false, nil)
	l.movies["audio"] = &Movie{ID: "audio", Status: StatusFailed, Probe: probe("mp4", Stream{CodecType: "audio", CodecName: "aac"}), Err: "this file has no video"}
	if m, ok := l.Get("audio"); !ok || m.Error == "" || m.Plan != "" {
		t.Fatal(m)
	}
}

func TestStorageRequiresDesktopRequest(t *testing.T) {
	l := NewLibrary(t.TempDir(), t.TempDir(), t.TempDir(), true, nil)
	handler := newHandler(l, "Test")
	for _, origin := range []string{"", "http://localhost:8765"} {
		req := httptest.NewRequest("POST", "/api/storage?action=clear", nil)
		req.RemoteAddr = "127.0.0.1:5000"
		if origin != "" {
			req.Header.Set("X-MovieStream-Desktop", "1")
			req.Header.Set("Origin", origin)
		}
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, req)
		if w.Code != 403 || !l.prepareAll {
			t.Fatal("unexpected access to storage")
		}
	}
}
