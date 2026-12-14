package main

import (
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"time"
)

// Watch progress lives on the server, so every TV (and the browser) sees where you stopped.
// It's kept in the data folder, not the cache: macOS may empty caches, and this is yours.

// Progress is where someone stopped watching a movie, and whether they've finished it.
type Progress struct {
	Position float64   `json:"position,omitempty"` // seconds; 0 when not started or finished
	Duration float64   `json:"duration,omitempty"`
	Watched  bool      `json:"watched,omitempty"` // played to (nearly) the end at some point
	Updated  time.Time `json:"updated"`
}

const (
	minResumePosition = 15   // seconds: less than this isn't worth resuming from
	finishedFraction  = 0.95 // past this, the movie counts as watched (the credits are rolling)
)

// loadProgress reads saved progress. Call it before the library is in use.
func (l *Library) loadProgress() {
	l.progress = map[string]*Progress{}
	b, err := os.ReadFile(l.progressPath())
	if err != nil {
		return
	}
	if err := json.Unmarshal(b, &l.progress); err != nil {
		log.Printf("Couldn't read saved watch progress: %v", err)
		l.progress = map[string]*Progress{}
	}
}

func (l *Library) progressPath() string { return filepath.Join(l.data, "progress.json") }

// SetProgress records that someone is at position seconds into a movie.
func (l *Library) SetProgress(id string, position, duration float64) (MovieView, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	m, ok := l.movies[id]
	if !ok {
		return MovieView{}, errNotFound
	}
	if duration <= 0 {
		duration = m.Duration
	}
	p := l.progress[id]
	if p == nil {
		p = &Progress{}
	}
	if position >= minResumePosition && duration > 0 && p.Position != position {
		l.playback.progress(id)
	}
	switch {
	case position < 0 || duration <= 0:
		return l.view(m), fmt.Errorf("position and duration must be positive")
	case position/duration >= finishedFraction:
		p.Position, p.Watched = 0, true
	case position < minResumePosition:
		return l.view(m), nil // just started, or seeking to the resume point: keep what we had
	default:
		p.Position = position
	}
	p.Duration, p.Updated = duration, time.Now()
	l.progress[id] = p
	l.saveProgress()
	return l.view(m), nil
}

// ClearProgress forgets where someone stopped and that they watched it ("Start Over",
// "Mark as Unwatched").
func (l *Library) ClearProgress(id string) (MovieView, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	m, ok := l.movies[id]
	if !ok {
		return MovieView{}, errNotFound
	}
	if _, had := l.progress[id]; had {
		delete(l.progress, id)
		l.saveProgress()
	}
	return l.view(m), nil
}

// SetWatched marks a movie as watched (and forgets the resume point) without playing it.
func (l *Library) SetWatched(id string) (MovieView, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	m, ok := l.movies[id]
	if !ok {
		return MovieView{}, errNotFound
	}
	l.progress[id] = &Progress{Watched: true, Duration: m.Duration, Updated: time.Now()}
	l.saveProgress()
	return l.view(m), nil
}

// saveProgress writes progress to disk. Call it with l.mu held; the file is small.
func (l *Library) saveProgress() {
	b, err := json.MarshalIndent(l.progress, "", "  ")
	if err == nil {
		tmp := l.progressPath() + ".tmp"
		if err = os.WriteFile(tmp, b, 0o644); err == nil {
			err = os.Rename(tmp, l.progressPath())
		}
	}
	if err != nil {
		log.Printf("Couldn't save watch progress: %v", err)
	}
}
