package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
)

// Probe is the part of ffprobe's output we use.
type Probe struct {
	Format struct {
		FormatName string `json:"format_name"`
		Duration   string `json:"duration"`
	} `json:"format"`
	Streams []Stream `json:"streams"`
}

type Stream struct {
	Index       int               `json:"index"`
	CodecType   string            `json:"codec_type"`
	CodecName   string            `json:"codec_name"`
	CodecTag    string            `json:"codec_tag_string"`
	Profile     string            `json:"profile"`
	PixFmt      string            `json:"pix_fmt"`
	Channels    int               `json:"channels"`
	Height      int               `json:"height"`
	Tags        map[string]string `json:"tags"`
	Disposition map[string]int    `json:"disposition"`
}

func loadOrProbe(src, cachePath string) (*Probe, error) {
	if b, err := os.ReadFile(cachePath); err == nil {
		var p Probe
		if json.Unmarshal(b, &p) == nil {
			return &p, nil
		}
	}
	out, err := exec.Command("ffprobe", "-v", "error", "-print_format", "json",
		"-show_format", "-show_streams", src).Output()
	if err != nil {
		var ee *exec.ExitError
		if errors.As(err, &ee) && len(ee.Stderr) > 0 {
			return nil, errors.New(strings.TrimSpace(string(ee.Stderr)))
		}
		return nil, err
	}
	var p Probe
	if err := json.Unmarshal(out, &p); err != nil {
		return nil, err
	}
	_ = os.WriteFile(cachePath, out, 0o644)
	return &p, nil
}

func (p *Probe) duration() float64 {
	d, _ := strconv.ParseFloat(p.Format.Duration, 64)
	return d
}

// video returns the main video stream, skipping embedded cover art.
func (p *Probe) video() *Stream {
	for i := range p.Streams {
		s := &p.Streams[i]
		if s.CodecType == "video" && s.Disposition["attached_pic"] == 0 {
			return s
		}
	}
	return nil
}

// audio returns the audio streams, the default one first.
func (p *Probe) audio() []*Stream {
	var def, rest []*Stream
	for i := range p.Streams {
		s := &p.Streams[i]
		if s.CodecType != "audio" {
			continue
		}
		if s.Disposition["default"] == 1 && len(def) == 0 {
			def = append(def, s)
		} else {
			rest = append(rest, s)
		}
	}
	return append(def, rest...)
}

// textSubtitles returns embedded subtitles that can be turned into text
// subtitles for Apple TV. Picture-based ones (Blu-ray PGS, DVD) are skipped.
func (p *Probe) textSubtitles() []*Stream {
	var out []*Stream
	for i := range p.Streams {
		s := &p.Streams[i]
		if s.CodecType == "subtitle" {
			switch s.CodecName {
			case "subrip", "ass", "ssa", "mov_text", "webvtt", "text":
				out = append(out, s)
			}
		}
	}
	return out
}

// Audio formats Apple TV plays in an MP4 file.
var appleAudio = map[string]bool{"aac": true, "ac3": true, "eac3": true, "alac": true, "mp3": true}

func needsVideoTranscode(v *Stream) bool {
	switch v.CodecName {
	case "h264":
		// Apple TV has no decoder for 10-bit or 4:2:2/4:4:4 H.264.
		return strings.Contains(v.PixFmt, "10") || strings.Contains(v.PixFmt, "12") ||
			strings.Contains(v.PixFmt, "422") || strings.Contains(v.PixFmt, "444")
	case "hevc":
		return false
	default:
		return true
	}
}

// playsAsIs reports whether Apple TV can play the original file directly.
func (p *Probe) playsAsIs(ext string) bool {
	switch strings.ToLower(ext) {
	case ".mp4", ".m4v", ".mov":
	default:
		return false
	}
	if !strings.Contains(p.Format.FormatName, "mp4") && !strings.Contains(p.Format.FormatName, "mov") {
		return false
	}
	v := p.video()
	if v == nil || needsVideoTranscode(v) {
		return false
	}
	// HEVC only plays on Apple devices when tagged hvc1 (not hev1).
	if v.CodecName == "hevc" && v.CodecTag != "hvc1" {
		return false
	}
	for _, a := range p.audio() {
		if !appleAudio[a.CodecName] {
			return false
		}
	}
	return true
}

// prepareArgs builds the ffmpeg command that turns a movie into an MP4 file
// Apple TV can play. Video and audio are copied untouched where possible
// (fast, no quality loss) and converted only where Apple TV can't play them.
func prepareArgs(m *Movie, out string, softwareVideo bool) []string {
	p := m.Probe
	a := []string{"-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-i", m.AbsPath}
	for _, sc := range m.Sidecars {
		a = append(a, "-i", sc.Path)
	}

	v := p.video()
	a = append(a, "-map", fmt.Sprintf("0:%d", v.Index))
	switch {
	case !needsVideoTranscode(v):
		a = append(a, "-c:v", "copy")
		if v.CodecName == "hevc" {
			a = append(a, "-tag:v", "hvc1")
		}
	case softwareVideo:
		a = append(a, "-c:v", "libx264", "-preset", "veryfast", "-crf", "20", "-pix_fmt", "yuv420p")
	default: // the Mac's hardware encoder: much faster
		a = append(a, "-c:v", "h264_videotoolbox", "-b:v", videoBitrate(v.Height), "-pix_fmt", "yuv420p")
	}

	for i, s := range p.audio() {
		if i == 8 {
			break
		}
		a = append(a, "-map", fmt.Sprintf("0:%d", s.Index))
		c := fmt.Sprintf(":a:%d", i)
		switch {
		case appleAudio[s.CodecName]:
			a = append(a, "-c"+c, "copy")
		case s.Channels > 2: // keep surround sound: Dolby Digital Plus
			a = append(a, "-c"+c, "eac3", "-b"+c, "640k")
			if s.Channels > 6 {
				a = append(a, "-ac"+c, "6")
			}
		default:
			a = append(a, "-c"+c, "aac", "-b"+c, "192k")
		}
		if i == 0 {
			a = append(a, "-disposition"+c, "default")
		} else {
			a = append(a, "-disposition"+c, "0")
		}
	}

	si := 0
	for _, s := range p.textSubtitles() {
		a = append(a, "-map", fmt.Sprintf("0:%d", s.Index))
		if lang := s.Tags["language"]; lang != "" {
			a = append(a, fmt.Sprintf("-metadata:s:s:%d", si), "language="+lang3(lang))
		}
		si++
	}
	for i, sc := range m.Sidecars {
		a = append(a, "-map", fmt.Sprintf("%d:0", i+1))
		a = append(a, fmt.Sprintf("-metadata:s:s:%d", si), "language="+lang3(sc.Lang))
		si++
	}
	if si > 0 {
		a = append(a, "-c:s", "mov_text", "-disposition:s", "0")
	}

	// Put the index first so a player can start reading a large movie
	// without fetching its tail and then jumping back to the beginning.
	return append(a, "-map_chapters", "0", "-movflags", "+faststart", "-f", "mp4", "-progress", "pipe:1", "-nostats", out)
}

func videoBitrate(height int) string {
	switch {
	case height > 1440:
		return "20M"
	case height > 800:
		return "8M"
	default:
		return "4M"
	}
}

// describePlan says in a few words what preparing a movie involves.
func describePlan(m *Movie) string {
	p := m.Probe
	parts := []string{}
	if needsVideoTranscode(p.video()) {
		parts = append(parts, "converting video (slow)")
	} else {
		parts = append(parts, "copying video")
	}
	conv := 0
	for _, s := range p.audio() {
		if !appleAudio[s.CodecName] {
			conv++
		}
	}
	if conv > 0 {
		parts = append(parts, fmt.Sprintf("converting %d audio track(s)", conv))
	}
	if n := len(p.textSubtitles()) + len(m.Sidecars); n > 0 {
		parts = append(parts, fmt.Sprintf("adding %d subtitle track(s)", n))
	}
	return strings.Join(parts, ", ")
}

var codecNames = map[string]string{
	"h264": "H.264", "hevc": "HEVC", "mpeg4": "MPEG-4", "mpeg2video": "MPEG-2", "vp9": "VP9",
	"av1": "AV1", "msmpeg4v3": "DivX", "wmv3": "WMV", "vc1": "VC-1", "eac3": "E-AC-3",
	"ac3": "AC-3", "aac": "AAC", "dts": "DTS", "truehd": "TrueHD", "mp3": "MP3", "flac": "FLAC",
	"opus": "Opus", "vorbis": "Vorbis", "alac": "ALAC", "pcm_s16le": "PCM", "pcm_s24le": "PCM",
}

func codecName(c string) string {
	if n, ok := codecNames[c]; ok {
		return n
	}
	return strings.ToUpper(c)
}

// formatSummary describes a file for people, e.g. "MKV · HEVC · DTS 5.1, AC-3 · 2 subtitles".
func formatSummary(m *Movie) string {
	parts := []string{strings.ToUpper(strings.TrimPrefix(filepath.Ext(m.AbsPath), "."))}
	if m.Probe == nil {
		return parts[0]
	}
	if v := m.Probe.video(); v != nil {
		parts = append(parts, codecName(v.CodecName))
	}
	var audio []string
	for _, a := range m.Probe.audio() {
		name := codecName(a.CodecName)
		switch {
		case a.Channels == 1:
			name += " mono"
		case a.Channels > 2:
			name += fmt.Sprintf(" %d.1", a.Channels-1)
		}
		audio = append(audio, name)
	}
	if len(audio) > 0 {
		parts = append(parts, strings.Join(audio, ", "))
	}
	switch n := len(m.Probe.textSubtitles()) + len(m.Sidecars); n {
	case 0:
	case 1:
		parts = append(parts, "1 subtitle")
	default:
		parts = append(parts, fmt.Sprintf("%d subtitles", n))
	}
	return strings.Join(parts, " · ")
}

// MP4 wants three-letter language codes; subtitle files often use two.
var twoToThree = map[string]string{
	"en": "eng", "es": "spa", "fr": "fra", "de": "deu", "it": "ita", "pt": "por", "nl": "nld",
	"ru": "rus", "uk": "ukr", "pl": "pol", "cs": "ces", "sk": "slk", "hu": "hun", "ro": "ron",
	"el": "ell", "tr": "tur", "sv": "swe", "no": "nor", "nb": "nob", "da": "dan", "fi": "fin",
	"he": "heb", "ar": "ara", "hi": "hin", "ja": "jpn", "ko": "kor", "zh": "zho", "th": "tha",
	"vi": "vie", "id": "ind", "ka": "kat", "bg": "bul", "hr": "hrv", "sr": "srp",
}

func lang3(l string) string {
	l = strings.ToLower(l)
	if t, ok := twoToThree[l]; ok {
		return t
	}
	if len(l) == 3 {
		return l
	}
	return "und"
}

var (
	yearRe  = regexp.MustCompile(`^(.*?)[\s._\-(\[]+((?:19|20)\d{2})(?:[\s._\-)\]]|$)`)
	junkRe  = regexp.MustCompile(`(?i)[\s._\-\[(]+(2160p|1080p|720p|576p|480p|4k|uhd|bluray|blu-ray|bdrip|brrip|web-?dl|webrip|hdtv|dvdrip|x264|x265|h\.?264|h\.?265|hevc|hdr|10bit|remux|proper|repack|extended|unrated)\b.*$`)
	spaceRe = regexp.MustCompile(`\s+`)
)

// parseTitle turns "The.Matrix.1999.1080p.BluRay.x264.mkv" into ("The Matrix", 1999).
func parseTitle(file string) (string, int) {
	base := file
	if i := strings.LastIndex(file, "."); i > 0 {
		base = file[:i]
	}
	return parseTitleStem(base)
}

func parseTitleStem(base string) (string, int) {
	title, year := base, 0
	if m := yearRe.FindStringSubmatch(base); m != nil && strings.TrimSpace(m[1]) != "" {
		title = m[1]
		year, _ = strconv.Atoi(m[2])
	} else {
		title = junkRe.ReplaceAllString(base, "")
	}
	title = strings.NewReplacer(".", " ", "_", " ").Replace(title)
	title = strings.Trim(spaceRe.ReplaceAllString(title, " "), " -([")
	if title == "" {
		title = base
	}
	return title, year
}
