package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"math"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"

	"gv"
)

const version = "0.1.0"

type streams struct {
	in       io.Reader
	out      io.Writer
	errOut   io.Writer
	errIsTTY bool
}

type sizeFlag struct {
	n   int64
	set bool
}

func (s *sizeFlag) String() string {
	if !s.set {
		return ""
	}
	return strconv.FormatInt(s.n, 10)
}

func (s *sizeFlag) Set(v string) error {
	n, err := parseSize(v)
	if err != nil {
		return err
	}
	s.n = n
	s.set = true
	return nil
}

type rateFlag struct{ v float64 }

func (r *rateFlag) String() string { return strconv.FormatFloat(r.v, 'g', -1, 64) }

func (r *rateFlag) Set(v string) error {
	rate, err := parseMeasurement(v)
	if err != nil || math.IsNaN(rate) || math.IsInf(rate, 0) || rate < 0 {
		return fmt.Errorf("invalid rate %q", v)
	}
	r.v = rate
	return nil
}

func parseMeasurement(v string) (float64, error) {
	s := strings.ToLower(strings.TrimSpace(v))
	if s == "" {
		return 0, errors.New("empty value")
	}
	i := 0
	for i < len(s) && (s[i] >= '0' && s[i] <= '9' || s[i] == '.') {
		i++
	}
	if i == 0 {
		return 0, fmt.Errorf("invalid value %q", v)
	}
	num, err := strconv.ParseFloat(s[:i], 64)
	if err != nil || math.IsNaN(num) || math.IsInf(num, 0) {
		return 0, fmt.Errorf("invalid value %q", v)
	}
	mult, ok := map[string]float64{
		"": 1, "b": 1,
		"k": 1 << 10, "kb": 1 << 10, "kib": 1 << 10,
		"m": 1 << 20, "mb": 1 << 20, "mib": 1 << 20,
		"g": 1 << 30, "gb": 1 << 30, "gib": 1 << 30,
		"t": 1 << 40, "tb": 1 << 40, "tib": 1 << 40,
	}[s[i:]]
	if !ok {
		return 0, fmt.Errorf("invalid suffix %q", s[i:])
	}
	return num * mult, nil
}

func parseSize(v string) (int64, error) {
	f, err := parseMeasurement(v)
	if err != nil {
		return 0, err
	}
	if f > math.MaxInt64 {
		return 0, fmt.Errorf("size too large %q", v)
	}
	return int64(f), nil
}

type cliReporter struct {
	inner gv.Reporter
}

func (c cliReporter) OnProgress(st gv.Stats) { c.inner.OnProgress(st) }

func (c cliReporter) OnError(err error) {
	if errors.Is(err, syscall.EPIPE) || errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		return
	}
	c.inner.OnError(err)
}

func main() {
	signal.Ignore(syscall.SIGPIPE)
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	os.Exit(run(ctx, os.Args[1:], streams{
		in:       os.Stdin,
		out:      os.Stdout,
		errOut:   os.Stderr,
		errIsTTY: gv.IsTerminal(os.Stderr),
	}))
}

func run(ctx context.Context, args []string, s streams) int {
	fs := flag.NewFlagSet("gv", flag.ContinueOnError)
	fs.SetOutput(s.errOut)
	fs.Usage = func() {
		fmt.Fprintln(s.errOut, "usage: gv [options] [SRC DEST]")
		fs.PrintDefaults()
	}

	var (
		size       sizeFlag
		progress   bool
		eta        bool
		bytesFlag  bool
		quiet      bool
		rate       rateFlag
		format     string
		recursive  bool
		showVer    bool
		showVerSht bool
	)
	fs.Var(&size, "s", "total size in bytes (suffixes K, M, G, T)")
	fs.BoolVar(&progress, "p", false, "show progress bar")
	fs.BoolVar(&eta, "e", false, "show ETA")
	fs.BoolVar(&bytesFlag, "b", false, "show bytes and rate")
	fs.BoolVar(&quiet, "q", false, "suppress progress output")
	fs.Var(&rate, "L", "rate limit in bytes per second (suffixes K, M, G; fractional allowed)")
	fs.Var(&rate, "rate-limit", "rate limit in bytes per second (suffixes K, M, G; fractional allowed)")
	fs.StringVar(&format, "format", "text", "output format: text or json")
	fs.BoolVar(&recursive, "r", false, "copy SRC to DEST recursively")
	fs.BoolVar(&recursive, "recursive", false, "copy SRC to DEST recursively")
	fs.BoolVar(&showVer, "version", false, "print version")
	fs.BoolVar(&showVerSht, "V", false, "print version")

	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return 0
		}
		return 2
	}
	if showVer || showVerSht {
		fmt.Fprintln(s.out, "gv", version)
		return 0
	}
	if fs.NArg() > 2 {
		fmt.Fprintf(s.errOut, "gv: unexpected argument %q\n", fs.Arg(2))
		return 2
	}
	format = strings.ToLower(format)
	if format != "text" && format != "json" {
		fmt.Fprintf(s.errOut, "gv: invalid format %q (want text or json)\n", format)
		return 2
	}

	selected := false
	fs.Visit(func(f *flag.Flag) {
		switch f.Name {
		case "p", "e", "b":
			selected = true
		}
	})

	reporter, ttyText, hasReporter := newReporter(s, quiet, format, selected, progress, eta, bytesFlag)

	// gv SRC DEST — рекурсивное копирование файла или каталога с прогрессом.
	if fs.NArg() == 2 {
		return runTreeCopy(ctx, fs.Arg(0), fs.Arg(1), s, reporter, ttyText, rate.v, size)
	}
	if fs.NArg() == 1 {
		fmt.Fprintf(s.errOut, "gv: unexpected argument %q (copy mode: gv [flags] SRC DEST)\n", fs.Arg(0))
		return 2
	}

	total := gv.UnknownTotal
	if size.set {
		total = size.n
	} else if f, ok := s.in.(*os.File); ok {
		if fi, err := f.Stat(); err == nil && fi.Mode().IsRegular() {
			total = fi.Size()
		}
	}

	opts := []gv.Option{
		gv.WithContext(ctx),
		gv.WithTotal(total),
		gv.WithRateLimit(rate.v),
	}
	if reporter != nil {
		opts = append(opts, gv.WithReporter(reporter))
	}

	m := gv.New(opts...)
	buf := make([]byte, 64*1024)
	_, copyErr := io.CopyBuffer(m.Writer(s.out), s.in, buf)
	m.Finish()
	if ttyText {
		fmt.Fprint(s.errOut, "\n")
	}

	if copyErr != nil {
		if errors.Is(copyErr, syscall.EPIPE) {
			return 0
		}
		if ctx.Err() != nil {
			return 130
		}
		if !hasReporter {
			fmt.Fprintf(s.errOut, "gv: %v\n", copyErr)
		}
		return 1
	}
	if ctx.Err() != nil {
		return 130
	}
	return 0
}

func newReporter(s streams, quiet bool, format string, selected, progress, eta, bytesFlag bool) (gv.Reporter, bool, bool) {
	if quiet {
		return nil, false, false
	}
	var renderer gv.Renderer
	ttyText := false
	switch {
	case format == "json":
		renderer = gv.JSONRenderer{}
	case s.errIsTTY:
		tr := gv.DefaultTTYRenderer()
		if f, ok := s.errOut.(*os.File); ok {
			tr.MaxWidth = gv.TerminalWidth(f)
		}
		if selected {
			tr.Progress = progress
			tr.ETA = eta
			tr.Bytes = bytesFlag
			tr.Rate = bytesFlag
		}
		renderer = tr
		ttyText = true
	}
	if renderer == nil {
		return nil, false, false
	}
	return cliReporter{gv.NewStreamReporter(s.errOut, renderer)}, ttyText, true
}

func runTreeCopy(ctx context.Context, src, dst string, s streams, reporter gv.Reporter, ttyText bool, rate float64, size sizeFlag) int {
	info, err := os.Lstat(src)
	if err != nil {
		fmt.Fprintf(s.errOut, "gv: %v\n", err)
		return 1
	}
	target := dst
	if di, statErr := os.Stat(dst); statErr == nil && di.IsDir() {
		target = filepath.Join(dst, filepath.Base(filepath.Clean(src)))
	}
	if filepath.Clean(src) == filepath.Clean(target) {
		fmt.Fprintf(s.errOut, "gv: source and destination are the same: %s\n", src)
		return 1
	}
	if info.IsDir() {
		if rel, relErr := filepath.Rel(src, target); relErr == nil && rel != "." && rel != ".." && !strings.HasPrefix(rel, ".."+string(os.PathSeparator)) {
			fmt.Fprintln(s.errOut, "gv: cannot copy a directory into itself")
			return 1
		}
	}

	total := gv.UnknownTotal
	if size.set {
		total = size.n
	} else {
		total, _ = treeSize(src)
	}

	opts := []gv.Option{
		gv.WithContext(ctx),
		gv.WithTotal(total),
		gv.WithRateLimit(rate),
	}
	if reporter != nil {
		opts = append(opts, gv.WithReporter(reporter))
	}
	m := gv.New(opts...)
	copyErr := copyTree(ctx, src, target, m)
	m.Finish()
	if ttyText {
		fmt.Fprint(s.errOut, "\n")
	}

	if copyErr != nil {
		if errors.Is(copyErr, syscall.EPIPE) {
			return 0
		}
		if ctx.Err() != nil {
			return 130
		}
		fmt.Fprintf(s.errOut, "gv: %v\n", copyErr)
		return 1
	}
	if ctx.Err() != nil {
		return 130
	}
	return 0
}

func treeSize(root string) (int64, int) {
	var total int64
	files := 0
	_ = filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() || d.Type()&os.ModeSymlink != 0 {
			return nil
		}
		info, err := d.Info()
		if err != nil || !info.Mode().IsRegular() {
			return nil
		}
		total += info.Size()
		files++
		return nil
	})
	return total, files
}

func copyTree(ctx context.Context, src, dst string, m *gv.Meter) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	info, err := os.Lstat(src)
	if err != nil {
		return err
	}
	switch {
	case info.Mode()&os.ModeSymlink != 0:
		return copySymlink(src, dst)
	case info.IsDir():
		_, statErr := os.Lstat(dst)
		created := os.IsNotExist(statErr)
		if statErr != nil && !os.IsNotExist(statErr) {
			return statErr
		}
		if err := os.MkdirAll(dst, info.Mode().Perm()); err != nil {
			return err
		}
		_ = os.Chmod(dst, info.Mode().Perm())
		entries, err := os.ReadDir(src)
		if err != nil {
			if created {
				_ = os.RemoveAll(dst)
			}
			return err
		}
		for _, entry := range entries {
			s := filepath.Join(src, entry.Name())
			d := filepath.Join(dst, entry.Name())
			if err := copyTree(ctx, s, d, m); err != nil {
				if created {
					_ = os.RemoveAll(dst)
				}
				return err
			}
		}
		return nil
	case info.Mode().IsRegular():
		return copyRegular(ctx, src, dst, info, m)
	default:
		return fmt.Errorf("unsupported file type: %s", src)
	}
}

func copyRegular(ctx context.Context, src, dst string, info os.FileInfo, m *gv.Meter) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()

	if existing, err := os.Lstat(dst); err == nil {
		if existing.IsDir() {
			return fmt.Errorf("destination is a directory: %s", dst)
		}
	} else if !os.IsNotExist(err) {
		return err
	}

	out, err := os.CreateTemp(filepath.Dir(dst), ".gv-copy-*")
	if err != nil {
		return err
	}
	tmp := out.Name()
	defer os.Remove(tmp)
	if err := out.Chmod(info.Mode().Perm()); err != nil {
		out.Close()
		return err
	}
	buf := make([]byte, 64*1024)
	if _, err := io.CopyBuffer(m.Writer(out), in, buf); err != nil {
		out.Close()
		return err
	}
	if err := out.Sync(); err != nil {
		out.Close()
		return err
	}
	if err := out.Close(); err != nil {
		return err
	}
	if err := os.Rename(tmp, dst); err != nil {
		return err
	}
	_ = os.Chtimes(dst, info.ModTime(), info.ModTime())
	if d, err := os.Open(filepath.Dir(dst)); err == nil {
		_ = d.Sync()
		_ = d.Close()
	}
	return nil
}

func copySymlink(src, dst string) error {
	target, err := os.Readlink(src)
	if err != nil {
		return err
	}
	if existing, err := os.Lstat(dst); err == nil {
		if existing.IsDir() {
			return fmt.Errorf("destination is a directory: %s", dst)
		}
		if err := os.Remove(dst); err != nil {
			return err
		}
	} else if !os.IsNotExist(err) {
		return err
	}
	return os.Symlink(target, dst)
}
