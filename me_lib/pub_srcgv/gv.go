// Package gv is a drop-in replacement for pv (Pipe Viewer).
//
// The package counts bytes, rate and ETA while data flows through a
// pipeline, applies a float64 rate limit and reports progress through
// pluggable renderers. It keeps no global state and is safe for
// concurrent use.
package gv

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
	"unsafe"
)

// UnknownTotal marks an unknown total size.
const UnknownTotal int64 = -1

// Stats is a consistent snapshot of meter counters.
type Stats struct {
	Bytes    int64
	Total    int64
	Duration time.Duration
	Rate     float64
	ETA      time.Duration
	Percent  float64
	Errors   int64
}

func computeStats(bytes, total, errors int64, elapsed time.Duration, rate float64) Stats {
	s := Stats{
		Bytes:    bytes,
		Total:    total,
		Duration: elapsed,
		Rate:     rate,
		Percent:  -1,
		Errors:   errors,
	}

	switch {
	case total < 0:
		s.Percent = -1
	case total == 0:
		s.Percent = 100
	default:
		p := float64(bytes) / float64(total) * 100
		if p < 0 {
			p = 0
		}
		if p > 100 {
			p = 100
		}
		s.Percent = p
	}

	if total > 0 && rate > 0 && bytes >= 0 && bytes < total {
		s.ETA = time.Duration(float64(total-bytes) / rate * float64(time.Second))
	}

	return s
}

const (
	defaultInterval = 250 * time.Millisecond
	defaultBuffer   = 32 * 1024
	minEMAWindow    = 50 * time.Millisecond
	emaAlpha        = 0.3
)

// Meter owns all counters and is safe for concurrent use.
type Meter struct {
	bytes      atomic.Int64
	errors     atomic.Int64
	total      atomic.Int64
	lastReport atomic.Int64
	limitBits  atomic.Uint64
	nextWait   atomic.Int64

	start time.Time

	snapMu   sync.Mutex
	lastTime time.Time
	lastByte int64
	ema      float64

	ctx        context.Context
	renderer   Renderer
	reporter   Reporter
	interval   time.Duration
	bufferSize int
}

type config struct {
	total      int64
	rateLimit  float64
	ctx        context.Context
	interval   time.Duration
	renderer   Renderer
	reporter   Reporter
	bufferSize int
}

// Option configures a Meter.
type Option func(*config)

// WithTotal sets the known total size in bytes. Use UnknownTotal when the
// size is not known.
func WithTotal(total int64) Option {
	return func(c *config) { c.total = total }
}

// WithRateLimit sets the maximum transfer rate in bytes per second. Zero
// means unlimited.
func WithRateLimit(bytesPerSecond float64) Option {
	return func(c *config) { c.rateLimit = bytesPerSecond }
}

// WithContext attaches a context used for cancellation and deadlines.
func WithContext(ctx context.Context) Option {
	return func(c *config) { c.ctx = ctx }
}

// WithInterval sets the progress reporting interval.
func WithInterval(d time.Duration) Option {
	return func(c *config) { c.interval = d }
}

// WithRenderer sets the progress renderer.
func WithRenderer(r Renderer) Option {
	return func(c *config) { c.renderer = r }
}

// WithReporter sets the progress reporter.
func WithReporter(r Reporter) Option {
	return func(c *config) { c.reporter = r }
}

// WithBufferSize sets the counter batching size in bytes.
func WithBufferSize(n int) Option {
	return func(c *config) { c.bufferSize = n }
}

// New creates a Meter with the given options.
func New(opts ...Option) *Meter {
	c := config{
		total:      UnknownTotal,
		ctx:        context.Background(),
		interval:   defaultInterval,
		bufferSize: defaultBuffer,
	}
	for _, o := range opts {
		if o != nil {
			o(&c)
		}
	}
	if c.ctx == nil {
		c.ctx = context.Background()
	}
	if c.interval <= 0 {
		c.interval = defaultInterval
	}
	if c.bufferSize <= 0 {
		c.bufferSize = defaultBuffer
	}
	if c.rateLimit < 0 {
		c.rateLimit = 0
	}
	if c.total < UnknownTotal {
		c.total = UnknownTotal
	}

	m := &Meter{
		start:      time.Now(),
		ctx:        c.ctx,
		renderer:   c.renderer,
		reporter:   c.reporter,
		interval:   c.interval,
		bufferSize: c.bufferSize,
	}
	m.total.Store(c.total)
	m.lastTime = m.start
	m.lastReport.Store(m.start.UnixNano())
	m.nextWait.Store(m.start.UnixNano())
	m.SetRateLimit(c.rateLimit)
	return m
}

// Stats returns a snapshot of the current counters.
func (m *Meter) Stats() Stats {
	now := time.Now()
	bytes := m.bytes.Load()
	total := m.total.Load()
	errors := m.errors.Load()

	m.snapMu.Lock()
	elapsed := now.Sub(m.lastTime)
	if elapsed >= minEMAWindow {
		inst := float64(bytes-m.lastByte) / elapsed.Seconds()
		if m.ema == 0 {
			m.ema = inst
		} else {
			m.ema = emaAlpha*inst + (1-emaAlpha)*m.ema
		}
		m.lastTime = now
		m.lastByte = bytes
	}
	rate := m.ema
	m.snapMu.Unlock()

	return computeStats(bytes, total, errors, now.Sub(m.start), rate)
}

type meterReader struct {
	m *Meter
	r io.Reader
}

func (r meterReader) Read(p []byte) (int, error) {
	n, err := r.r.Read(p)
	if n > 0 {
		r.m.bytes.Add(int64(n))
	}
	if err != nil && err != io.EOF {
		r.m.fail(err)
	}
	return n, err
}

type meterWriter struct {
	m *Meter
	w io.Writer
}

func (w meterWriter) Write(p []byte) (int, error) {
	if err := w.m.ctx.Err(); err != nil {
		return 0, err
	}
	if err := w.m.wait(w.m.ctx, len(p)); err != nil {
		return 0, err
	}
	n, err := w.w.Write(p)
	if n > 0 {
		w.m.bytes.Add(int64(n))
	}
	if err != nil {
		w.m.fail(err)
		return n, err
	}
	if n != len(p) {
		err = io.ErrShortWrite
		w.m.fail(err)
		return n, err
	}
	w.m.maybeReport()
	return n, nil
}

// Reader wraps r so that every byte read is counted.
func (m *Meter) Reader(r io.Reader) io.Reader { return meterReader{m: m, r: r} }

// Writer wraps w so that every byte written is counted. A write error is
// returned immediately without draining the remaining data.
func (m *Meter) Writer(w io.Writer) io.Writer { return meterWriter{m: m, w: w} }

func (m *Meter) fail(err error) {
	m.errors.Add(1)
	if m.reporter != nil {
		safeReporter{m.reporter}.OnError(err)
	}
}

func (m *Meter) maybeReport() {
	if m.reporter == nil {
		return
	}
	now := time.Now().UnixNano()
	last := m.lastReport.Load()
	if now-last < int64(m.interval) || !m.lastReport.CompareAndSwap(last, now) {
		return
	}
	safeReporter{m.reporter}.OnProgress(m.Stats())
}

// Finish emits a final progress snapshot to the reporter.
func (m *Meter) Finish() {
	if m.reporter == nil {
		return
	}
	safeReporter{m.reporter}.OnProgress(m.Stats())
}

func throttleDuration(n int, bytesPerSecond float64) time.Duration {
	if n <= 0 || !(bytesPerSecond > 0) || math.IsInf(bytesPerSecond, 1) {
		return 0
	}
	ns := float64(n) / bytesPerSecond * float64(time.Second)
	if ns <= 0 {
		return 0
	}
	if ns > float64(math.MaxInt64) {
		return time.Duration(math.MaxInt64)
	}
	return time.Duration(ns)
}

// SetRateLimit changes the transfer rate in bytes per second. Zero or a
// negative value disables the limit. The new value applies to the next chunk.
func (m *Meter) SetRateLimit(bytesPerSecond float64) {
	if math.IsNaN(bytesPerSecond) || bytesPerSecond < 0 || math.IsInf(bytesPerSecond, 1) {
		bytesPerSecond = 0
	}
	m.limitBits.Store(math.Float64bits(bytesPerSecond))
}

// RateLimit returns the current transfer rate in bytes per second.
func (m *Meter) RateLimit() float64 {
	return math.Float64frombits(m.limitBits.Load())
}

func (m *Meter) wait(ctx context.Context, n int) error {
	d := throttleDuration(n, m.RateLimit())
	if d == 0 {
		return nil
	}
	if err := ctx.Err(); err != nil {
		return err
	}

	now := time.Now().UnixNano()
	var next int64
	for {
		prev := m.nextWait.Load()
		next = prev + int64(d)
		if next < now {
			next = now
		}
		if m.nextWait.CompareAndSwap(prev, next) {
			break
		}
	}
	if next == now {
		return nil
	}

	t := time.NewTimer(time.Duration(next - now))
	defer t.Stop()
	select {
	case <-t.C:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

// Renderer turns a Stats snapshot into bytes. Implementations must be pure
// with respect to Stats and must not touch the data source.
type Renderer interface {
	Render(Stats) []byte
}

// Reporter receives progress and error callbacks from a Meter.
type Reporter interface {
	OnProgress(Stats)
	OnError(error)
}

// NullRenderer discards all progress output.
type NullRenderer struct{}

// Render implements Renderer.
func (NullRenderer) Render(Stats) []byte { return nil }

// NullReporter ignores all callbacks.
type NullReporter struct{}

// OnProgress implements Reporter.
func (NullReporter) OnProgress(Stats) {}

// OnError implements Reporter.
func (NullReporter) OnError(error) {}

type safeReporter struct{ r Reporter }

func (s safeReporter) OnProgress(st Stats) {
	defer func() { _ = recover() }()
	s.r.OnProgress(st)
}

func (s safeReporter) OnError(err error) {
	defer func() { _ = recover() }()
	s.r.OnError(err)
}

// StreamReporter writes rendered progress to an io.Writer.
type StreamReporter struct {
	mu   sync.Mutex
	W    io.Writer
	R    Renderer
	last []byte
}

// NewStreamReporter returns a StreamReporter writing to w with renderer r.
func NewStreamReporter(w io.Writer, r Renderer) *StreamReporter {
	return &StreamReporter{W: w, R: r}
}

// OnProgress implements Reporter.
func (s *StreamReporter) OnProgress(st Stats) {
	r := s.R
	if r == nil {
		r = NullRenderer{}
	}
	b := r.Render(st)
	if len(b) == 0 || s.W == nil {
		return
	}
	s.mu.Lock()
	if bytes.Equal(b, s.last) {
		s.mu.Unlock()
		return
	}
	s.last = append(s.last[:0], b...)
	_, _ = s.W.Write(b)
	s.mu.Unlock()
}

// OnError implements Reporter.
func (s *StreamReporter) OnError(err error) {
	if s.W == nil || err == nil {
		return
	}
	s.mu.Lock()
	fmt.Fprintf(s.W, "gv: %v\n", err)
	s.mu.Unlock()
}

// TTYRenderer renders a human readable progress line.
type TTYRenderer struct {
	Name     string
	Width    int
	MaxWidth int
	Progress bool
	Bytes    bool
	Rate     bool
	ETA      bool
}

// DefaultTTYRenderer returns a TTYRenderer with all fields enabled.
func DefaultTTYRenderer() TTYRenderer {
	return TTYRenderer{Width: 20, Progress: true, Bytes: true, Rate: true, ETA: true}
}

// Render implements Renderer. The returned line is meant to overwrite the
// previous one and has no trailing newline.
func (r TTYRenderer) Render(st Stats) []byte {
	var sb strings.Builder
	if r.Name != "" {
		sb.WriteString(r.Name)
		sb.WriteString(": ")
	}
	if r.Progress && st.Total >= 0 {
		fmt.Fprintf(&sb, "%3.0f%% [%s] ", st.Percent, progressBar(st.Percent, r.width()))
	}
	if r.Bytes {
		sb.WriteString(humanBytes(float64(st.Bytes)))
		if st.Total >= 0 {
			sb.WriteString(" / ")
			sb.WriteString(humanBytes(float64(st.Total)))
		}
		sb.WriteByte(' ')
	}
	if r.Rate {
		sb.WriteString(humanBytes(st.Rate))
		sb.WriteString("/s ")
	}
	if r.ETA && st.Total > 0 && st.Rate > 0 {
		sb.WriteString("eta ")
		sb.WriteString(formatDuration(st.ETA))
		sb.WriteByte(' ')
	}
	out := strings.TrimRight(sb.String(), " ")
	if max := r.MaxWidth - 1; max > 0 && len(out) > max {
		if i := strings.LastIndexByte(out[:max], ' '); i > 0 {
			out = out[:i]
		} else {
			out = out[:max]
		}
	}
	return []byte("\r\x1b[K" + out)
}

func (r TTYRenderer) width() int {
	if r.Width <= 0 {
		return 20
	}
	return r.Width
}

func progressBar(percent float64, width int) string {
	if percent < 0 {
		percent = 0
	}
	if percent > 100 {
		percent = 100
	}
	filled := int(math.Round(percent / 100 * float64(width)))
	if filled > width {
		filled = width
	}
	if filled < 0 {
		filled = 0
	}
	if filled == width {
		return strings.Repeat("=", width)
	}
	return strings.Repeat("=", filled) + ">" + strings.Repeat(" ", width-filled-1)
}

func humanBytes(v float64) string {
	if math.IsNaN(v) || math.IsInf(v, 0) || v < 0 {
		v = 0
	}
	const unit = 1024
	if v < unit {
		return fmt.Sprintf("%.0fB", v)
	}
	units := [...]string{"KiB", "MiB", "GiB", "TiB", "PiB", "EiB"}
	i := 0
	for v >= unit*unit && i < len(units)-1 {
		v /= unit
		i++
	}
	v /= unit
	switch {
	case v < 10:
		return fmt.Sprintf("%.2f%s", v, units[i])
	case v < 100:
		return fmt.Sprintf("%.1f%s", v, units[i])
	default:
		return fmt.Sprintf("%.0f%s", v, units[i])
	}
}

func formatDuration(d time.Duration) string {
	if d <= 0 {
		return "0:00:00"
	}
	total := int64(d / time.Second)
	h := total / 3600
	m := (total % 3600) / 60
	s := total % 60
	return fmt.Sprintf("%d:%02d:%02d", h, m, s)
}

// JSONRenderer renders a Stats snapshot as a single JSON line.
type JSONRenderer struct{}

type jsonStats struct {
	Bytes      int64   `json:"bytes"`
	Total      int64   `json:"total"`
	DurationMS int64   `json:"duration_ms"`
	Rate       float64 `json:"rate"`
	ETAMS      int64   `json:"eta_ms"`
	Percent    float64 `json:"percent"`
	Errors     int64   `json:"errors"`
}

// Render implements Renderer.
func (JSONRenderer) Render(st Stats) []byte {
	b, err := json.Marshal(jsonStats{
		Bytes:      st.Bytes,
		Total:      st.Total,
		DurationMS: st.Duration.Milliseconds(),
		Rate:       st.Rate,
		ETAMS:      st.ETA.Milliseconds(),
		Percent:    st.Percent,
		Errors:     st.Errors,
	})
	if err != nil {
		return nil
	}
	return append(b, '\n')
}

// TerminalWidth returns the terminal width of f in columns, or 0 if unknown.
func TerminalWidth(f *os.File) int {
	if f == nil {
		return 0
	}
	var ws struct {
		Row, Col, Xpixel, Ypixel uint16
	}
	_, _, errno := syscall.Syscall6(
		syscall.SYS_IOCTL,
		f.Fd(),
		uintptr(syscall.TIOCGWINSZ),
		uintptr(unsafe.Pointer(&ws)),
		0, 0, 0,
	)
	if errno != 0 {
		return 0
	}
	return int(ws.Col)
}

// IsTerminal reports whether f refers to a terminal.
func IsTerminal(f *os.File) bool {
	if f == nil {
		return false
	}
	var t syscall.Termios
	_, _, errno := syscall.Syscall6(
		syscall.SYS_IOCTL,
		f.Fd(),
		uintptr(syscall.TCGETS),
		uintptr(unsafe.Pointer(&t)),
		0, 0, 0,
	)
	return errno == 0
}
