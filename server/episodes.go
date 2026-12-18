package main

import (
	"fmt"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
)

// Episode adds browsing information to a playable file. The first file in
// season order supplies the series artwork, never another episode's progress.
type Episode struct {
	SeriesID    string `json:"seriesID"`
	Series      string `json:"series"`
	Season      int    `json:"season"`
	Number      int    `json:"number"`
	Label       string `json:"label"`
	First       bool   `json:"first"`
	Count       int    `json:"count"`
	LatestAdded int64  `json:"latestAdded"`
}

const (
	markerStart = `(?i)(?:^|[ ._\[(\-])`
	markerEnd   = `(?:$|[ ._\])\-])`
	episodePart = `e(?:p(?:isode)?)?[ ._-]*(\d{1,3})`
)

var (
	seasonEpisode = regexp.MustCompile(markerStart + `s(?:eason)?[ ._-]*(\d{1,2})[ ._-]*` + episodePart + markerEnd)
	shortEpisode  = regexp.MustCompile(markerStart + `(\d{1,2})x(\d{1,3})` + markerEnd)
	episodeOnly   = regexp.MustCompile(markerStart + episodePart + markerEnd)
	seasonFolder  = regexp.MustCompile(`(?i)^(?:(.*?)[ ._-])?s(?:eason)?[ ._-]*(\d{1,2})$`)
	numberedFile  = regexp.MustCompile(`^(\d{1,3})` + markerEnd)
)

// Parse the episode marker before parseTitle strips a year and everything
// following it. Bare numbers need an explicit season folder for context.
func parseEpisode(path string) (*Episode, int) {
	dir, file := filepath.Split(path)
	stem := strings.TrimSuffix(file, filepath.Ext(file))
	dir = filepath.Clean(dir)
	folder := filepath.Base(dir)
	season := 1
	s := seasonFolder.FindStringSubmatch(folder)
	if s != nil {
		season, _ = strconv.Atoi(s[2])
		folder = s[1]
		if folder == "" {
			folder = filepath.Base(filepath.Dir(dir))
		}
	}
	match := seasonEpisode.FindStringSubmatchIndex(stem)
	if match == nil {
		match = shortEpisode.FindStringSubmatchIndex(stem)
	}
	if match == nil {
		match = episodeOnly.FindStringSubmatchIndex(stem)
	}
	if match == nil && s != nil {
		match = numberedFile.FindStringSubmatchIndex(stem)
	}
	if match == nil {
		return nil, 0
	}
	digits := match[2:]
	if len(digits) == 4 {
		season, _ = strconv.Atoi(stem[digits[0]:digits[1]])
		digits = digits[2:]
	}
	number, _ := strconv.Atoi(stem[digits[0]:digits[1]])
	prefix := strings.Trim(stem[:match[0]], " ._-([")
	if prefix == "" {
		prefix = folder
	}
	if prefix == "" || prefix == "." || prefix == string(filepath.Separator) {
		return nil, 0
	}
	series, year := parseTitleStem(prefix)
	label := fmt.Sprintf("S%02dE%02d", season, number)
	suffix := junkRe.ReplaceAllString(" "+stem[match[1]:], "")
	suffix = strings.NewReplacer(".", " ", "_", " ").Replace(suffix)
	if name := strings.Trim(spaceRe.ReplaceAllString(suffix, " "), " -(["); name != "" {
		label += " · " + name
	}
	return &Episode{SeriesID: metaKey(series, year), Series: series, Season: season, Number: number, Label: label}, year
}

func (e *Episode) before(other *Episode, file, otherFile string) bool {
	if e.Season != other.Season {
		return e.Season < other.Season
	}
	if e.Number != other.Number {
		return e.Number < other.Number
	}
	return file < otherFile
}

// Recompute membership even for unchanged files when siblings arrive or
// disappear. Publish new snapshots so responses already in flight stay valid.
func groupEpisodes(movies map[string]*Movie) {
	groups := map[string][]*Movie{}
	for _, m := range movies {
		if e := m.Episode; e != nil {
			groups[e.SeriesID] = append(groups[e.SeriesID], m)
		}
	}
	for _, group := range groups {
		first := group[0]
		latest := first.ModTime.Unix()
		for _, m := range group[1:] {
			latest = max(latest, m.ModTime.Unix())
			if m.Episode.before(first.Episode, m.RelPath, first.RelPath) {
				first = m
			}
		}
		for _, m := range group {
			e := *m.Episode
			e.Series, e.First, e.Count, e.LatestAdded = first.Episode.Series, m == first, len(group), latest
			m.Episode = &e
		}
	}
}
