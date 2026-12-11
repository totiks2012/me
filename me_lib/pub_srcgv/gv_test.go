package gv

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"math"
	"os"
	"strings"
	"sync"
	"testing"
	"time"
)

type recordReporter struct {
	mu       sync.Mutex
	progress []Stats
	failures []error
}

func (r *recordReporter) OnProgress(s Stats) {
	r.mu.Lock()
	r.progress = append(r.progress, s)
	r.mu.Unlock()
}

func (r *recordReporter) OnError(err error) {
	r.mu.Lock()
	r.failures = append(r.failures, err)
	r.mu.Unlock()
}

func (r *recordReporter) summary() (int, int) {
	r.mu.Lock()
	defer r.mu.Unlock()
	return len(r.progress), len(r.failures)
}

type failingWriter struct {
	calls int
	err   error
}

func (w *failingWriter) Write([]byte) (int, error) {
	w.calls++
	return 0, w.err
}

type shortWriter struct{}

func (shortWriter) Write(p []byte) (int, error) {
	if len(p) == 0 {
		return 0, nil
	}
	return len(p) - 1, nil
}

type errAfterWriter struct {
	limit int
	n     int
}

func (w *errAfterWriter) Write(p []byte) (int, error) {
	remaining := w.limit - w.n
	if remaining <= 0 {
		return 0, errors.New("write failed")
	}
	if len(p) > remaining {
		p = p[:remaining]
	}
	w.n += len(p)
	return len(p), nil
}

type errorReader struct{ read bool }

func (r *errorReader) Read(p []byte) (int, error) {
	if r.read {
		return 0, errors.New("read failed")
	}
	r.read = true
	return copy(p, "ab"), nil
}

type panicReporter struct{ progress, failure bool }

func (p *panicReporter) OnProgress(Stats) { p.progress = true; panic("boom") }
func (p *panicReporter) OnError(error)    { p.failure = true; panic("boom") }

func TestComputeStats(t *testing.T) {
	tests := []struct {
		name    string
		bytes   int64
		total   int64
		errors  int64
		elapsed time.Duration
		rate    float64
		percent float64
		eta     time.Duration
	}{
		{"unknown total", 10, UnknownTotal, 0, time.Second, 5, -1, 0},
		{"half", 50, 100, 0, time.Second, 10, 50, 5 * time.Second},
		{"complete", 100, 100, 0, time.Second, 10, 100, 0},
		{"over total clamps", 150, 100, 0, time.Second, 10, 100, 0},
		{"zero total", 0, 0, 0, time.Second, 0, 100, 0},
		{"zero rate has no eta", 50, 100, 0, time.Second, 0, 50, 0},
		{"negative bytes clamp", -5, 100, 0, time.Second, 10, 0, 0},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			s := computeStats(tt.bytes, tt.total, tt.errors, tt.elapsed, tt.rate)
			if s.Percent != tt.percent {
				t.Fatalf("Percent = %v, want %v", s.Percent, tt.percent)
			}
			if s.ETA != tt.eta {
				t.Fatalf("ETA = %v, want %v", s.ETA, tt.eta)
			}
			if s.Bytes != tt.bytes || s.Total != tt.total || s.Errors != tt.errors {
				t.Fatalf("fields mismatch: %+v", s)
			}
			if s.Duration != tt.elapsed || s.Rate != tt.rate {
				t.Fatalf("timing fields mismatch: %+v", s)
			}
		})
	}
}

func TestNewDefaults(t *testing.T) {
	m := New()
	s := m.Stats()
	if s.Total != UnknownTotal {
		t.Fatalf("Total = %d, want %d", s.Total, UnknownTotal)
	}
	if s.Percent != -1 {
		t.Fatalf("Percent = %v, want -1", s.Percent)
	}
	if s.Bytes != 0 {
		t.Fatalf("Bytes = %d, want 0", s.Bytes)
	}
	if s.ETA != 0 || s.Rate != 0 {
		t.Fatalf("unexpected rate/eta: %+v", s)
	}
	if s.Duration < 0 {
		t.Fatalf("Duration = %v, want >= 0", s.Duration)
	}
}

func TestOptions(t *testing.T) {
	m := New(
		nil,
		WithTotal(200),
		WithRateLimit(1024.5),
		WithContext(context.Background()),
		WithInterval(10*time.Millisecond),
		WithRenderer(NullRenderer{}),
		WithReporter(NullReporter{}),
		WithBufferSize(4096),
	)
	s := m.Stats()
	if s.Total != 200 {
		t.Fatalf("Total = %d, want 200", s.Total)
	}
	if s.Percent != 0 {
		t.Fatalf("Percent = %v, want 0", s.Percent)
	}
}

func TestOptionsClampInvalid(t *testing.T) {
	m := New(WithTotal(-99), WithRateLimit(-1), WithInterval(-time.Second), WithBufferSize(-1))
	if s := m.Stats(); s.Total != UnknownTotal {
		t.Fatalf("Total = %d, want %d", s.Total, UnknownTotal)
	}
	if m.interval != defaultInterval {
		t.Fatalf("interval = %v, want %v", m.interval, defaultInterval)
	}
	if m.bufferSize != defaultBuffer {
		t.Fatalf("bufferSize = %d, want %d", m.bufferSize, defaultBuffer)
	}
}

func TestNullImplementations(t *testing.T) {
	var _ Renderer = NullRenderer{}
	var _ Reporter = NullReporter{}
	if b := (NullRenderer{}).Render(Stats{}); b != nil {
		t.Fatalf("Render = %q, want nil", b)
	}
}

func TestSafeReporterRecovers(t *testing.T) {
	p := &panicReporter{}
	s := safeReporter{p}
	s.OnProgress(Stats{})
	s.OnError(nil)
	if !p.progress || !p.failure {
		t.Fatalf("reporter was not called: %+v", p)
	}
}

func TestWriterErrorImmediate(t *testing.T) {
	rep := &recordReporter{}
	m := New(WithReporter(rep))
	broken := errors.New("broken pipe")
	dst := &failingWriter{err: broken}

	n, err := m.Writer(dst).Write([]byte("data"))
	if !errors.Is(err, broken) {
		t.Fatalf("err = %v, want %v", err, broken)
	}
	if n != 0 {
		t.Fatalf("n = %d, want 0", n)
	}
	if dst.calls != 1 {
		t.Fatalf("underlying calls = %d, want 1", dst.calls)
	}
	if s := m.Stats(); s.Errors != 1 || s.Bytes != 0 {
		t.Fatalf("stats = %+v, want Errors=1 Bytes=0", s)
	}
	if _, failures := rep.summary(); failures != 1 {
		t.Fatalf("reported failures = %d, want 1", failures)
	}
}

func TestWriterShortWrite(t *testing.T) {
	m := New()
	n, err := m.Writer(shortWriter{}).Write([]byte("abcd"))
	if !errors.Is(err, io.ErrShortWrite) {
		t.Fatalf("err = %v, want %v", err, io.ErrShortWrite)
	}
	if n != 3 {
		t.Fatalf("n = %d, want 3", n)
	}
	if s := m.Stats(); s.Errors != 1 || s.Bytes != 3 {
		t.Fatalf("stats = %+v, want Errors=1 Bytes=3", s)
	}
}

func TestWriterCounts(t *testing.T) {
	m := New()
	w := m.Writer(io.Discard)
	chunk := make([]byte, 256)
	for i := 0; i < 10; i++ {
		if _, err := w.Write(chunk); err != nil {
			t.Fatalf("write %d: %v", i, err)
		}
	}
	if s := m.Stats(); s.Bytes != 2560 || s.Errors != 0 {
		t.Fatalf("stats = %+v, want Bytes=2560", s)
	}
}

func TestReaderCounts(t *testing.T) {
	m := New()
	data, err := io.ReadAll(m.Reader(strings.NewReader("hello")))
	if err != nil {
		t.Fatal(err)
	}
	if string(data) != "hello" {
		t.Fatalf("data = %q", data)
	}
	if s := m.Stats(); s.Bytes != 5 {
		t.Fatalf("Bytes = %d, want 5", s.Bytes)
	}
}

func TestReaderErrorReported(t *testing.T) {
	rep := &recordReporter{}
	m := New(WithReporter(rep))
	buf := make([]byte, 8)
	r := m.Reader(&errorReader{})
	if _, err := r.Read(buf); err != nil {
		t.Fatalf("first read: %v", err)
	}
	if _, err := r.Read(buf); err == nil {
		t.Fatal("second read: want error")
	}
	if s := m.Stats(); s.Errors != 1 || s.Bytes != 2 {
		t.Fatalf("stats = %+v, want Errors=1 Bytes=2", s)
	}
	if _, failures := rep.summary(); failures != 1 {
		t.Fatalf("reported failures = %d, want 1", failures)
	}
}

func TestConcurrentWriters(t *testing.T) {
	m := New()
	w := m.Writer(io.Discard)
	var wg sync.WaitGroup
	for g := 0; g < 8; g++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			chunk := make([]byte, 16)
			for i := 0; i < 500; i++ {
				if _, err := w.Write(chunk); err != nil {
					t.Errorf("write: %v", err)
					return
				}
			}
		}()
	}
	wg.Wait()
	if s := m.Stats(); s.Bytes != 8*500*16 || s.Errors != 0 {
		t.Fatalf("stats = %+v, want Bytes=%d", s, 8*500*16)
	}
}

func TestContextCancel(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	m := New(WithContext(ctx))
	dst := &failingWriter{err: errors.New("must not be called")}
	n, err := m.Writer(dst).Write([]byte("x"))
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("err = %v, want %v", err, context.Canceled)
	}
	if n != 0 || dst.calls != 0 {
		t.Fatalf("n = %d, calls = %d, want 0/0", n, dst.calls)
	}
}

func TestIntervalReport(t *testing.T) {
	rep := &recordReporter{}
	m := New(WithReporter(rep), WithInterval(time.Millisecond))
	w := m.Writer(io.Discard)
	if _, err := w.Write([]byte("a")); err != nil {
		t.Fatal(err)
	}
	time.Sleep(2 * time.Millisecond)
	if _, err := w.Write([]byte("b")); err != nil {
		t.Fatal(err)
	}
	if progress, _ := rep.summary(); progress != 1 {
		t.Fatalf("progress reports = %d, want 1", progress)
	}
}

func TestFinish(t *testing.T) {
	rep := &recordReporter{}
	New(WithReporter(rep)).Finish()
	if progress, _ := rep.summary(); progress != 1 {
		t.Fatalf("progress reports = %d, want 1", progress)
	}
	New().Finish()
}

func TestZeroAlloc(t *testing.T) {
	m := New()
	w := m.Writer(io.Discard)
	chunk := make([]byte, 1024)
	if allocs := testing.AllocsPerRun(1000, func() {
		if _, err := w.Write(chunk); err != nil {
			t.Fatal(err)
		}
	}); allocs != 0 {
		t.Fatalf("Write allocates %.2f per call, want 0", allocs)
	}
}

func TestThrottleDuration(t *testing.T) {
	tests := []struct {
		name string
		n    int
		rate float64
		want time.Duration
	}{
		{"fractional", 1, 0.5, 2 * time.Second},
		{"exact", 100, 1000, 100 * time.Millisecond},
		{"fractional rate", 10, 2.5, 4 * time.Second},
		{"empty chunk", 0, 10, 0},
		{"unlimited", 10, 0, 0},
		{"negative rate", 10, -1, 0},
		{"nan rate", 10, math.NaN(), 0},
		{"infinite rate", 10, math.Inf(1), 0},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := throttleDuration(tt.n, tt.rate); got != tt.want {
				t.Fatalf("throttleDuration(%d, %v) = %v, want %v", tt.n, tt.rate, got, tt.want)
			}
		})
	}
}

func TestRateLimitDowngrade(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	m := New(WithContext(ctx))
	w := m.Writer(io.Discard)
	if _, err := w.Write([]byte("x")); err != nil {
		t.Fatalf("unlimited write: %v", err)
	}

	m.SetRateLimit(0.5)
	start := time.Now()
	_, err := w.Write([]byte("x"))
	if !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("err = %v, want %v", err, context.DeadlineExceeded)
	}
	if elapsed := time.Since(start); elapsed < 40*time.Millisecond {
		t.Fatalf("write returned too fast: %v", elapsed)
	}
	if s := m.Stats(); s.Bytes != 1 {
		t.Fatalf("Bytes = %d, want 1 (blocked chunk must not be counted)", s.Bytes)
	}
}

func TestRateLimitDisabled(t *testing.T) {
	m := New(WithRateLimit(0.5))
	m.SetRateLimit(0)
	start := time.Now()
	if _, err := m.Writer(io.Discard).Write([]byte("x")); err != nil {
		t.Fatal(err)
	}
	if elapsed := time.Since(start); elapsed > 100*time.Millisecond {
		t.Fatalf("unlimited write took %v", elapsed)
	}
	if got := m.RateLimit(); got != 0 {
		t.Fatalf("RateLimit = %v, want 0", got)
	}
}

func TestSetRateLimitNormalizes(t *testing.T) {
	m := New()
	for _, bad := range []float64{-5, math.NaN(), math.Inf(1)} {
		m.SetRateLimit(bad)
		if got := m.RateLimit(); got != 0 {
			t.Fatalf("SetRateLimit(%v) = %v, want 0", bad, got)
		}
	}
	m.SetRateLimit(1.25)
	if got := m.RateLimit(); got != 1.25 {
		t.Fatalf("RateLimit = %v, want 1.25", got)
	}
}

func TestRateLimitContextCancel(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	m := New(WithContext(ctx), WithRateLimit(1))
	done := make(chan error, 1)
	go func() {
		_, err := m.Writer(io.Discard).Write([]byte("x"))
		done <- err
	}()
	time.Sleep(10 * time.Millisecond)
	cancel()
	select {
	case err := <-done:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("err = %v, want %v", err, context.Canceled)
		}
	case <-time.After(time.Second):
		t.Fatal("write did not return after cancel")
	}
	if s := m.Stats(); s.Bytes != 0 {
		t.Fatalf("Bytes = %d, want 0", s.Bytes)
	}
}

func TestTTYRenderFull(t *testing.T) {
	st := Stats{Bytes: 512, Total: 1024, Duration: time.Second, Rate: 1024, ETA: time.Second, Percent: 50}
	got := string(DefaultTTYRenderer().Render(st))
	want := "\r\x1b[K 50% [==========>         ] 512B / 1.00KiB 1.00KiB/s eta 0:00:01"
	if got != want {
		t.Fatalf("Render =\n%q\nwant\n%q", got, want)
	}
}

func TestTTYRenderUnknownTotal(t *testing.T) {
	st := Stats{Bytes: 2048, Total: UnknownTotal, Rate: 100, Percent: -1}
	got := string(DefaultTTYRenderer().Render(st))
	want := "\r\x1b[K2.00KiB 100B/s"
	if got != want {
		t.Fatalf("Render = %q, want %q", got, want)
	}
}

func TestTTYRenderFields(t *testing.T) {
	st := Stats{Bytes: 512, Total: 1024, Percent: 50}
	got := string(TTYRenderer{Bytes: true}.Render(st))
	if want := "\r\x1b[K512B / 1.00KiB"; got != want {
		t.Fatalf("Render = %q, want %q", got, want)
	}
	got = string(TTYRenderer{Progress: true, Width: 10}.Render(st))
	if want := "\r\x1b[K 50% [=====>    ]"; got != want {
		t.Fatalf("Render = %q, want %q", got, want)
	}
}

func TestTTYRenderMaxWidth(t *testing.T) {
	st := Stats{Bytes: 512, Total: 1024, Duration: time.Second, Rate: 1024, ETA: time.Second, Percent: 50}
	r := DefaultTTYRenderer()
	r.MaxWidth = 20
	got := r.Render(st)
	if !bytes.HasPrefix(got, []byte("\r\x1b[K")) {
		t.Fatalf("Render missing erase prefix: %q", got)
	}
	if visible := got[len("\r\x1b[K"):]; len(visible) > r.MaxWidth {
		t.Fatalf("visible width = %d, max %d: %q", len(visible), r.MaxWidth, visible)
	}
}

func TestJSONRender(t *testing.T) {
	st := Stats{Bytes: 512, Total: 1024, Duration: 2 * time.Second, Rate: 1024, ETA: time.Second, Percent: 50, Errors: 3}
	line := JSONRenderer{}.Render(st)
	if !bytes.HasSuffix(line, []byte("\n")) {
		t.Fatalf("json line has no newline: %q", line)
	}
	var got map[string]any
	if err := json.Unmarshal(line, &got); err != nil {
		t.Fatalf("invalid json: %v", err)
	}
	checks := map[string]float64{
		"bytes": 512, "total": 1024, "duration_ms": 2000,
		"rate": 1024, "eta_ms": 1000, "percent": 50, "errors": 3,
	}
	for k, want := range checks {
		if got[k] != want {
			t.Fatalf("%s = %v, want %v", k, got[k], want)
		}
	}
}

func TestHumanBytes(t *testing.T) {
	tests := []struct {
		in   float64
		want string
	}{
		{0, "0B"},
		{1023, "1023B"},
		{1024, "1.00KiB"},
		{1536, "1.50KiB"},
		{10 * 1024, "10.0KiB"},
		{100 * 1024, "100KiB"},
		{1024 * 1024, "1.00MiB"},
	}
	for _, tt := range tests {
		if got := humanBytes(tt.in); got != tt.want {
			t.Fatalf("humanBytes(%v) = %q, want %q", tt.in, got, tt.want)
		}
	}
}

func TestProgressBar(t *testing.T) {
	tests := []struct {
		percent float64
		width   int
		want    string
	}{
		{0, 10, ">         "},
		{50, 10, "=====>    "},
		{100, 10, "=========="},
		{150, 10, "=========="},
		{-5, 10, ">         "},
	}
	for _, tt := range tests {
		if got := progressBar(tt.percent, tt.width); got != tt.want {
			t.Fatalf("progressBar(%v, %d) = %q, want %q", tt.percent, tt.width, got, tt.want)
		}
	}
}

func TestFormatDuration(t *testing.T) {
	tests := []struct {
		in   time.Duration
		want string
	}{
		{0, "0:00:00"},
		{-time.Second, "0:00:00"},
		{90 * time.Second, "0:01:30"},
		{3661 * time.Second, "1:01:01"},
	}
	for _, tt := range tests {
		if got := formatDuration(tt.in); got != tt.want {
			t.Fatalf("formatDuration(%v) = %q, want %q", tt.in, got, tt.want)
		}
	}
}

func TestIsTerminalNonFile(t *testing.T) {
	if IsTerminal(nil) {
		t.Fatal("IsTerminal(nil) = true")
	}
	f, err := os.Open(os.DevNull)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if IsTerminal(f) {
		t.Fatal("IsTerminal(/dev/null) = true")
	}
}

func TestStreamReporter(t *testing.T) {
	var buf bytes.Buffer
	rep := NewStreamReporter(&buf, JSONRenderer{})
	rep.OnProgress(Stats{Bytes: 1})
	rep.OnProgress(Stats{Bytes: 1})
	rep.OnError(os.ErrClosed)
	out := buf.String()
	lines := strings.Split(strings.TrimRight(out, "\n"), "\n")
	if len(lines) != 2 {
		t.Fatalf("lines = %d (%q), want 2", len(lines), out)
	}
	if !strings.Contains(lines[0], `"bytes":1`) {
		t.Fatalf("first line = %q", lines[0])
	}
	if lines[1] != "gv: "+os.ErrClosed.Error() {
		t.Fatalf("second line = %q", lines[1])
	}
	NewStreamReporter(nil, nil).OnProgress(Stats{})
	NewStreamReporter(nil, nil).OnError(os.ErrClosed)
}

func FuzzWriter(f *testing.F) {
	f.Add([]byte("hello world"), uint8(0), uint8(0))
	f.Add([]byte{}, uint8(1), uint8(0))
	f.Add([]byte("payload"), uint8(2), uint8(0))
	f.Add([]byte("payload"), uint8(3), uint8(0))
	f.Add([]byte("cancelled"), uint8(0), uint8(1))

	f.Fuzz(func(t *testing.T, data []byte, mode uint8, cancel uint8) {
		ctx, cancelFn := context.WithCancel(context.Background())
		defer cancelFn()
		if cancel%2 == 1 {
			cancelFn()
		}
		m := New(WithContext(ctx))
		var dst io.Writer = io.Discard
		switch mode % 4 {
		case 1:
			dst = &failingWriter{err: errors.New("boom")}
		case 2:
			dst = shortWriter{}
		case 3:
			dst = &errAfterWriter{limit: len(data) / 2}
		}
		w := m.Writer(dst)
		n, err := w.Write(data)
		if n < 0 || n > len(data) {
			t.Fatalf("n = %d, len = %d", n, len(data))
		}
		if err != nil && !errors.Is(err, io.ErrShortWrite) && ctx.Err() == nil && mode%4 == 0 {
			t.Fatalf("unexpected error on discard writer: %v", err)
		}

		st := m.Stats()
		if st.Bytes < 0 || st.Bytes > int64(len(data)) {
			t.Fatalf("Bytes = %d, data = %d", st.Bytes, len(data))
		}
		if st.Percent < -1 || st.Percent > 100 {
			t.Fatalf("Percent = %v", st.Percent)
		}
		if math.IsNaN(st.Rate) || math.IsInf(st.Rate, 0) || st.Rate < 0 {
			t.Fatalf("Rate = %v", st.Rate)
		}
		if st.ETA < 0 {
			t.Fatalf("ETA = %v", st.ETA)
		}
	})
}

var benchSink []byte

func BenchmarkTTYRender(b *testing.B) {
	r := DefaultTTYRenderer()
	st := Stats{Bytes: 512 * 1024, Total: 1024 * 1024, Duration: 2 * time.Second, Rate: 256 * 1024, ETA: 2 * time.Second, Percent: 50}
	b.ReportAllocs()
	for i := 0; i < b.N; i++ {
		benchSink = r.Render(st)
	}
}

func BenchmarkJSONRender(b *testing.B) {
	st := Stats{Bytes: 512 * 1024, Total: 1024 * 1024, Duration: 2 * time.Second, Rate: 256 * 1024, ETA: 2 * time.Second, Percent: 50}
	b.ReportAllocs()
	for i := 0; i < b.N; i++ {
		benchSink = JSONRenderer{}.Render(st)
	}
}

func BenchmarkWrite(b *testing.B) {
	m := New()
	w := m.Writer(io.Discard)
	chunk := make([]byte, 1448)
	b.SetBytes(int64(len(chunk)))
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := w.Write(chunk); err != nil {
			b.Fatal(err)
		}
	}
}
