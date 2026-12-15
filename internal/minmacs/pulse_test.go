package minmacs

import (
	"context"
	"fmt"
	"os"
	"slices"
	"strings"
	"testing"
	"time"
)

const host = "host_air_01"
const ts = 1797282000

func golden(t testing.TB) string {
	t.Helper()
	data, err := os.ReadFile("testdata/system.pulse.v1.json")
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

func TestWire(t *testing.T) {
	raw := golden(t)
	if got := HostID("11111111-2222-3333-4444-555555555555"); got != "11111111222233334444555555555555" {
		t.Fatal(got)
	}
	for _, valid := range []string{raw, raw + strings.Repeat(" ", limit-len(raw))} {
		if _, err := decode([]byte(valid), host, ts); err != nil {
			t.Fatal(err)
		}
	}
	for _, change := range [][2]string{
		{"v1", "v2"}, {host, "wrong_host"}, {host, "X"}, {"f9a3d177", "a"}, {"f9a3d177", strings.Repeat("x", 33)}, {"1797282000", "1797282001"},
		{"\"epoch\":7", "\"extra\":7,\"epoch\":7"}, {"\"seq\":418", "\"seq\":418,\"seq\":418"}, {"\"age\":20", "\"age\":20,\"\\u0061ge\":20"},
		{"\"age\":20", "\"Age\":20"}, {"\"usedMiB\":25400", "\"usedMiB\":null"}, {"\"swift\":1", "\"new\":1"}, {"vite", "run this"}, {"sprint", "/private"}, {"3170", "65536"}, {"false", "0"}, {"\"staleAfterSec\":15", "\"staleAfterSec\":60"},
	} {
		if _, err := decode([]byte(strings.Replace(raw, change[0], change[1], 1)), host, ts); err == nil {
			t.Errorf("accepted %v", change)
		}
	}
	for _, bad := range []string{raw + "{}", raw + "!", raw[:10], raw + strings.Repeat(" ", 2049-len(raw))} {
		if _, err := decode([]byte(bad), host, ts); err == nil {
			t.Error("invalid bytes accepted")
		}
	}
}

func TestBudget(t *testing.T) {
	var b Budget
	for _, n := range []int{121, 120, 120, 17, 16, 1} {
		line := strings.Repeat("a", n)
		want := n == 120 || n == 16
		if (b.take(line) != "") != want {
			t.Fatalf("length %d, used %d", n, b.used)
		}
	}
	if b.used != 256 {
		t.Fatal(b.used)
	}
	for _, v := range []string{"æ", "a\n", "\x00", "\x7f"} {
		if (&Budget{}).take(v) != "" {
			t.Errorf("accepted %q", v)
		}
	}
}

type fixture struct {
	*Reader
	nowTime time.Time
	raw     string
	reads   int
	err     error
}

func setup(t testing.TB) *fixture {
	f := &fixture{nowTime: time.Unix(ts, 0), raw: golden(t)}
	f.Reader = newReader(host, func() ([]byte, error) { f.reads++; return []byte(f.raw), f.err }, func() time.Time { return f.nowTime })
	if delay := f.poll(); delay != 5*time.Second {
		t.Fatal(delay)
	}
	return f
}

func TestUnchanged(t *testing.T) {
	f := setup(t)
	if got := f.ForTurn("a", "hello"); got != "MinMacs phase=sprint pressure=normal quota=warn cpu=34% free=41984MiB" {
		t.Fatal(got)
	}
	var times []time.Duration
	for range 1000 {
		start := time.Now()
		if got := f.ForTurn("a", "hello"); got != "" {
			t.Fatal(got)
		}
		times = append(times, time.Since(start))
	}
	slices.Sort(times)
	if times[989] >= time.Millisecond || f.reads != 1 {
		t.Fatalf("p99 %v, %d reads", times[989], f.reads)
	}
	t.Log("p99", times[989])
	var b Budget
	for _, line := range []string{f.Prompt("b", &b), f.SystemPulse(&b), f.Inspect(&b)} {
		if line == "" || len(line) > 120 || strings.ContainsAny(line, "/\n") || strings.Contains(line, host) || strings.Contains(line, "vite") {
			t.Fatal(line)
		}
	}
}

func TestAgeAndRetry(t *testing.T) {
	f := setup(t)
	for _, c := range []struct {
		age  int64
		want string
	}{{15, "MinMacs"}, {16, "stale age=16s"}, {60, "stale age=60s"}, {61, "Sensor utilgjengelig"}, {1, "Sensor utilgjengelig"}} {
		f.nowTime = time.Unix(ts+c.age, 0)
		delay := f.poll()
		got := f.SystemPulse(&Budget{})
		if !strings.HasPrefix(got, c.want) {
			t.Errorf("%d: %q", c.age, got)
		}
		if c.age != 15 && f.Prompt("new", &Budget{}) != "" {
			t.Fatal("expired prompt")
		}
		if c.age == 61 && delay != 30*time.Second {
			t.Fatal(delay)
		}
	}
	f.err = os.ErrNotExist
	if f.poll() != 300*time.Second {
		t.Fatal("missing")
	}
	f.err = os.ErrPermission
	if f.poll() != 30*time.Second {
		t.Fatal("stopped")
	}
	r := start(context.Background(), host, "", "linux")
	if r.ForTurn("a", "system_pulse()") != "unsupported" || r.ForTurn("a", "hello") != "" {
		t.Fatal("linux")
	}
}

func TestOrdering(t *testing.T) {
	f := setup(t)
	for _, c := range [][2]string{{"\"epoch\":7", "\"epoch\":6"}, {"418", "417"}, {"f9a3d177", "other_run"}, {"34", "35"}} {
		f.raw = strings.Replace(golden(t), c[0], c[1], 1)
		if f.poll() != stoppedRetry || f.live {
			t.Error(c)
		}
	}
	f.raw = strings.NewReplacer("\"epoch\":7", "\"epoch\":8", "418", "1", "f9a3d177", "other_run").Replace(golden(t))
	if f.poll() != pollInterval || !f.live {
		t.Fatal("new epoch")
	}
}

func (f *fixture) next(t *testing.T, seconds int, changes ...string) {
	t.Helper()
	f.nowTime = f.nowTime.Add(time.Duration(seconds) * time.Second)
	changes = append(changes, "\"seq\":418", fmt.Sprintf("\"seq\":%d", f.last.seq+1), "1797282000", fmt.Sprint(f.nowTime.Unix()))
	f.raw = strings.NewReplacer(changes...).Replace(golden(t))
	if f.poll() != pollInterval {
		t.Fatal("rejected sample")
	}
}

func TestConfirmedTransitions(t *testing.T) {
	for _, c := range [][2]string{{"sprint", "idle"}, {"normal", "warning"}, {"warn", "ok"}} {
		f := setup(t)
		f.ForTurn("a", "hello")
		for i, wait := range []int{1, 9, 1, 5} {
			f.next(t, wait, c[0], c[1])
			if line := f.ForTurn("a", "question"); (line != "") != (i == 2) {
				t.Fatalf("turn %d: %s", i, line)
			}
		}
	}
}

func TestAdvice(t *testing.T) {
	f := setup(t)
	f.next(t, 10)
	if !strings.Contains(f.ForTurn("a", "hello"), "review quota") {
		t.Fatal("no sustained advice")
	}
	if strings.Contains(f.ForTurn("b", "hello"), "review") {
		t.Fatal("repeat")
	}
	f.next(t, 86401)
	f.next(t, 10)
	if strings.Contains(f.ForTurn("c", "hello"), "review") {
		t.Fatal("no recovery")
	}
	normal := []string{"warn", "ok", "unknown\"],", "ok\"],"}
	f.next(t, 1, normal...)
	f.next(t, 1, normal...)
	f.next(t, 1)
	f.next(t, 10)
	if !strings.Contains(f.ForTurn("d", "hello"), "review quota") {
		t.Fatal("no rearm")
	}
	f.ForTurn("d", "system_pulse(decline quota)")
	f.next(t, 86401, normal...)
	f.next(t, 1, normal...)
	f.next(t, 1)
	f.next(t, 10)
	if strings.Contains(f.ForTurn("e", "hello"), "review") {
		t.Fatal("declined")
	}
	for _, c := range [][2]string{{"6144", "5119"}, {"false", "true"}, {"180", "301"}, {"6144", "null"}} {
		f = setup(t)
		f.next(t, 10, c[0], c[1])
		if strings.Contains(f.ForTurn("a", "question"), "review") {
			t.Fatal(c)
		}
	}
}

func TestBackgroundReadsOnlyLocalFixture(t *testing.T) {
	path := t.TempDir() + "/pulse"
	raw := strings.Replace(golden(t), "1797282000", fmt.Sprint(time.Now().Unix()), 1)
	if err := os.WriteFile(path, []byte(raw), 0600); err != nil {
		t.Fatal(err)
	}
	r := start(t.Context(), host, path, "darwin")
	deadline := time.Now().Add(3 * time.Second)
	for !strings.Contains(r.ForTurn("a", "system_pulse()"), "phase=sprint") {
		if time.Now().After(deadline) {
			t.Fatal("background poll did not load the fixture")
		}
		time.Sleep(time.Millisecond)
	}
}

func TestPressureCooldownAndDecline(t *testing.T) {
	f := setup(t)
	check := func(session string, want bool) {
		t.Helper()
		got := f.ForTurn(session, "hello")
		if strings.Contains(got, "review pressure") != want {
			t.Errorf("%s: %q", session, got)
		}
	}
	high := []string{"normal", "critical", "6144", "5120"}
	check("first", false)
	f.next(t, 1, high...)
	check("first", false)
	f.next(t, 10, high...)
	check("first", true)
	for i, step := range []int{1, 86400, 86400, 7 * 86400} {
		if i == 2 {
			f.ForTurn("first", "system_pulse(decline pressure)")
		}
		f.next(t, step)
		f.next(t, 1)
		f.next(t, 1, high...)
		f.next(t, 10, high...)
		check(fmt.Sprint(i), i == 1 || i == 3)
	}
}
