package testutil

import (
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
	"time"
)

// Lab1Broker returns the address of a running message broker of Laboratory 1.
//
//   - LAB1_BROKER_ADDR set (docker compose run --rm tests): the broker
//     container of the compose file;
//   - otherwise the broker is built from ../Laborator1 (the sibling folder of
//     the repository) and started on a free port for this test;
//   - neither available: the test is skipped.
func Lab1Broker(t testing.TB) string {
	t.Helper()
	if addr := os.Getenv("LAB1_BROKER_ADDR"); addr != "" {
		return addr
	}
	_, file, _, _ := runtime.Caller(0)
	lab1 := filepath.Join(filepath.Dir(file), "..", "..", "..", "Laborator1")
	if _, err := os.Stat(filepath.Join(lab1, "go.mod")); err != nil {
		t.Skip("broker of Laboratory 1 not available (set LAB1_BROKER_ADDR or keep ../Laborator1)")
	}
	bin := filepath.Join(t.TempDir(), "lab1-broker")
	build := exec.Command("go", "build", "-o", bin, "./src/integration-service")
	build.Dir = lab1
	if out, err := build.CombinedOutput(); err != nil {
		t.Fatalf("build the Lab 1 broker: %v\n%s", err, out)
	}
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := l.Addr().String()
	l.Close()
	cmd := exec.Command(bin, "-listen", addr, "-admin", "", "-data", t.TempDir(),
		"-max-attempts", "10", "-retry-base", "100ms", "-ack-timeout", "10s")
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = cmd.Process.Kill(); _ = cmd.Wait() })
	for i := 0; i < 100; i++ {
		if c, err := net.Dial("tcp", addr); err == nil {
			c.Close()
			return addr
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatal(fmt.Errorf("the Lab 1 broker did not start on %s", addr))
	return ""
}
