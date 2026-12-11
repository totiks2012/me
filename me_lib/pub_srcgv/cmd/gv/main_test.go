package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

func runCLI(t *testing.T, ctx context.Context, args []string, in io.Reader, tty bool) (int, string, string) {
	t.Helper()
	var out, errOut bytes.Buffer
	code := run(ctx, args, streams{in: in, out: &out, errOut: &errOut, errIsTTY: tty})
	return code, out.String(), errOut.String()
}

func lastLine(s string) string {
	lines := strings.Split(strings.TrimRight(s, "\n"), "\n")
	return lines[len(lines)-1]
}

func TestParseSize(t *testing.T) {
	tests := []struct {
		in   string
		want int64
		ok   bool
	}{
		{"0", 0, true},
		{"1024", 1024, true},
		{"1k", 1024, true},
		{"1K", 1024, true},
		{"1.5M", 1572864, true},
		{"2GiB", 2 << 30, true},
		{"10b", 10, true},
		{"", 0, false},
		{"abc", 0, false},
		{"-1", 0, false},
		{"1x", 0, false},
		{"1.2.3", 0, false},
	}
	for _, tt := range tests {
		got, err := parseSize(tt.in)
		if tt.ok && err != nil {
			t.Fatalf("parseSize(%q): %v", tt.in, err)
		}
		if !tt.ok && err == nil {
			t.Fatalf("parseSize(%q) = %d, want error", tt.in, got)
		}
		if tt.ok && got != tt.want {
			t.Fatalf("parseSize(%q) = %d, want %d", tt.in, got, tt.want)
		}
	}
}

func TestRunVersion(t *testing.T) {
	code, out, _ := runCLI(t, context.Background(), []string{"--version"}, strings.NewReader(""), false)
	if code != 0 {
		t.Fatalf("code = %d, want 0", code)
	}
	if !strings.Contains(out, "gv "+version) {
		t.Fatalf("out = %q, want version", out)
	}
}

func TestRunCopyQuiet(t *testing.T) {
	code, out, errOut := runCLI(t, context.Background(), []string{"-q"}, strings.NewReader("hello"), true)
	if code != 0 {
		t.Fatalf("code = %d, want 0", code)
	}
	if out != "hello" {
		t.Fatalf("out = %q, want %q", out, "hello")
	}
	if errOut != "" {
		t.Fatalf("stderr = %q, want empty", errOut)
	}
}

func TestRunJSON(t *testing.T) {
	code, out, errOut := runCLI(t, context.Background(), []string{"-s", "4", "--format", "json"}, strings.NewReader("abcd"), false)
	if code != 0 {
		t.Fatalf("code = %d, want 0", code)
	}
	if out != "abcd" {
		t.Fatalf("out = %q", out)
	}
	var st map[string]any
	if err := json.Unmarshal([]byte(lastLine(errOut)), &st); err != nil {
		t.Fatalf("invalid json %q: %v", errOut, err)
	}
	if st["bytes"] != float64(4) || st["total"] != float64(4) || st["percent"] != float64(100) {
		t.Fatalf("stats = %v", st)
	}
}

func TestRunAutoSizeFromFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "data")
	if err := os.WriteFile(path, []byte("abcdef"), 0o600); err != nil {
		t.Fatal(err)
	}
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	code, _, errOut := runCLI(t, context.Background(), []string{"--format", "json"}, f, false)
	if code != 0 {
		t.Fatalf("code = %d, want 0", code)
	}
	var st map[string]any
	if err := json.Unmarshal([]byte(lastLine(errOut)), &st); err != nil {
		t.Fatalf("invalid json %q: %v", errOut, err)
	}
	if st["total"] != float64(6) || st["percent"] != float64(100) {
		t.Fatalf("stats = %v", st)
	}
}

func TestRunTTYText(t *testing.T) {
	code, out, errOut := runCLI(t, context.Background(), []string{"-s", "4"}, strings.NewReader("abcd"), true)
	if code != 0 {
		t.Fatalf("code = %d, want 0", code)
	}
	if out != "abcd" {
		t.Fatalf("out = %q", out)
	}
	if !strings.Contains(errOut, "%") || !strings.Contains(errOut, "\r") {
		t.Fatalf("stderr = %q, want progress line", errOut)
	}
	if !strings.HasSuffix(errOut, "\n") {
		t.Fatalf("stderr = %q, want trailing newline", errOut)
	}
}

func TestRunTTYSelectedFields(t *testing.T) {
	code, _, errOut := runCLI(t, context.Background(), []string{"-s", "4", "-b"}, strings.NewReader("abcd"), true)
	if code != 0 {
		t.Fatalf("code = %d, want 0", code)
	}
	if !strings.Contains(errOut, "4B") {
		t.Fatalf("stderr = %q, want bytes", errOut)
	}
	if strings.Contains(errOut, "%") {
		t.Fatalf("stderr = %q, want no progress bar", errOut)
	}
}

func TestRunTreeCopyDir(t *testing.T) {
	dir := t.TempDir()
	src := filepath.Join(dir, "src")
	if err := os.MkdirAll(filepath.Join(src, "sub"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(src, "a.txt"), []byte("hello"), 0o640); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(src, "sub", "b.txt"), []byte("world!"), 0o600); err != nil {
		t.Fatal(err)
	}
	dst := filepath.Join(dir, "dst")

	code, out, errOut := runCLI(t, context.Background(), []string{"--format", "json", src, dst}, strings.NewReader(""), false)
	if code != 0 {
		t.Fatalf("code = %d, stderr=%q", code, errOut)
	}
	if out != "" {
		t.Fatalf("stdout = %q, want empty", out)
	}
	for name, want := range map[string]string{
		"a.txt":                       "hello",
		filepath.Join("sub", "b.txt"): "world!",
	} {
		got, err := os.ReadFile(filepath.Join(dst, name))
		if err != nil {
			t.Fatalf("read %s: %v", name, err)
		}
		if string(got) != want {
			t.Errorf("%s = %q, want %q", name, got, want)
		}
	}
	var st map[string]any
	if err := json.Unmarshal([]byte(lastLine(errOut)), &st); err != nil {
		t.Fatalf("invalid json %q: %v", errOut, err)
	}
	if st["total"] != float64(11) || st["percent"] != float64(100) {
		t.Fatalf("stats = %v", st)
	}
}

func TestRunTreeCopyFileIntoDir(t *testing.T) {
	dir := t.TempDir()
	src := filepath.Join(dir, "one.bin")
	if err := os.WriteFile(src, []byte("abc"), 0o644); err != nil {
		t.Fatal(err)
	}
	dstDir := filepath.Join(dir, "out")
	if err := os.MkdirAll(dstDir, 0o755); err != nil {
		t.Fatal(err)
	}

	code, _, errOut := runCLI(t, context.Background(), []string{"-q", src, dstDir}, strings.NewReader(""), false)
	if code != 0 {
		t.Fatalf("code = %d, stderr=%q", code, errOut)
	}
	got, err := os.ReadFile(filepath.Join(dstDir, "one.bin"))
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != "abc" {
		t.Fatalf("copy = %q, want %q", got, "abc")
	}
}

func TestRunInvalidArguments(t *testing.T) {
	tests := [][]string{
		{"--format", "yaml"},
		{"-L", "-1"},
		{"-L", "NaN"},
		{"extra"},
		{"-s", "bogus"},
	}
	for _, args := range tests {
		code, _, _ := runCLI(t, context.Background(), args, strings.NewReader(""), false)
		if code != 2 {
			t.Fatalf("args %v: code = %d, want 2", args, code)
		}
	}
}

type epipeWriter struct{}

func (epipeWriter) Write([]byte) (int, error) { return 0, syscall.EPIPE }

func TestRunEPIPEIsSilent(t *testing.T) {
	for _, args := range [][]string{{"-q"}, {"--format", "json"}, {"-s", "4"}} {
		var errOut bytes.Buffer
		code := run(context.Background(), args, streams{
			in:       strings.NewReader("abcd"),
			out:      epipeWriter{},
			errOut:   &errOut,
			errIsTTY: args[0] == "-s",
		})
		if code != 0 {
			t.Fatalf("args %v: code = %d, want 0", args, code)
		}
		if strings.Contains(errOut.String(), "broken pipe") {
			t.Fatalf("args %v: stderr leaks broken pipe: %q", args, errOut.String())
		}
	}
}

func TestRunContextCancelled(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	code, _, errOut := runCLI(t, ctx, []string{"-q"}, strings.NewReader("abcd"), false)
	if code != 130 {
		t.Fatalf("code = %d, want 130", code)
	}
	if errOut != "" {
		t.Fatalf("stderr = %q, want empty", errOut)
	}
}

func TestRunRateLimit(t *testing.T) {
	data := bytes.Repeat([]byte("x"), 2000)
	start := time.Now()
	code, out, _ := runCLI(t, context.Background(), []string{"-q", "-L", "20000"}, bytes.NewReader(data), false)
	elapsed := time.Since(start)
	if code != 0 {
		t.Fatalf("code = %d, want 0", code)
	}
	if len(out) != len(data) {
		t.Fatalf("copied %d bytes, want %d", len(out), len(data))
	}
	if elapsed < 50*time.Millisecond {
		t.Fatalf("copy took %v, want >= 50ms with -L 20000 and 2000 bytes", elapsed)
	}
}

func TestBinarySIGPIPE(t *testing.T) {
	bin := filepath.Join(t.TempDir(), "gv")
	build := exec.Command("go", "build", "-o", bin, ".")
	build.Stderr = os.Stderr
	if err := build.Run(); err != nil {
		t.Fatalf("build: %v", err)
	}

	stdoutR, stdoutW, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	var errBuf bytes.Buffer
	cmd := exec.Command(bin, "-q")
	cmd.Stdin = bytes.NewReader(make([]byte, 1<<20))
	cmd.Stdout = stdoutW
	cmd.Stderr = &errBuf
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	stdoutW.Close()
	if _, err := io.ReadFull(stdoutR, make([]byte, 10)); err != nil {
		t.Fatalf("read: %v", err)
	}
	stdoutR.Close()

	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	select {
	case err := <-done:
		if err != nil {
			var exitErr *exec.ExitError
			if errors.As(err, &exitErr) {
				t.Fatalf("gv exited with %d after EPIPE, stderr=%q", exitErr.ExitCode(), errBuf.String())
			}
			t.Fatalf("wait: %v", err)
		}
	case <-time.After(10 * time.Second):
		_ = cmd.Process.Kill()
		t.Fatal("gv did not exit after EPIPE")
	}
}
