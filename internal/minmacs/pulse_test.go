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
	if got := BoundHost("11111111-2222-3333-4444-555555555555", "@execution_host_id"); got != "11111111222233334444555555555555" {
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
		{"\"age\":20", "\"Age\":20"}, {"\"usedMiB\":25400", "\"usedMiB\":-1"}, {"\"swift\":1", "\"new\":1"}, {"vite", "run this"}, {"sprint", "/private"}, {"3170", "65536"}, {"false", "0"}, {"\"staleAfterSec\":15", "\"staleAfterSec\":60"},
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
	if got := f.ForTurn("a", "build"); got != "MinMacs phase=sprint pressure=normal quota=unknown cpu=34% free=41984MiB retention=warn" {
		t.Fatal(got)
	}
	var times []time.Duration
	for range 1000 {
		start := time.Now()
		if got := f.ForTurn("a", "build"); got != "" {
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
	r := start(context.Background(), host, "", "linux", nil)
	if r.ForTurn("a", "system_pulse()") != "unsupported" || r.ForTurn("a", "build") != "" {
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
		f.ForTurn("a", "build")
		for i, wait := range []int{1, 9, 1, 5} {
			f.next(t, wait, c[0], c[1])
			if line := f.ForTurn("a", "disk"); (line != "") != (i == 2) {
				t.Fatalf("turn %d: %s", i, line)
			}
		}
	}
}

func TestAdvice(t *testing.T) {
	f := setup(t)
	quota := "warn"
	f.fleetQuota = func() string { return quota }
	f.next(t, 1)
	f.next(t, 10)
	if !strings.Contains(f.ForTurn("a", "build"), "review quota") {
		t.Fatal("no sustained advice")
	}
	if strings.Contains(f.ForTurn("b", "build"), "review") {
		t.Fatal("repeat")
	}
	f.next(t, 86401)
	f.next(t, 10)
	if strings.Contains(f.ForTurn("c", "build"), "review") {
		t.Fatal("no recovery")
	}
	normal := []string{"warn", "ok", "unknown\"],", "ok\"],"}
	quota = "ok"
	f.next(t, 1, normal...)
	f.next(t, 1, normal...)
	quota = "warn"
	f.next(t, 1)
	f.next(t, 10)
	if !strings.Contains(f.ForTurn("d", "build"), "review quota") {
		t.Fatal("no rearm")
	}
	f.ForTurn("d", "system_pulse(decline quota)")
	quota = "ok"
	f.next(t, 86401, normal...)
	f.next(t, 1, normal...)
	quota = "warn"
	f.next(t, 1)
	f.next(t, 10)
	if strings.Contains(f.ForTurn("e", "build"), "review") {
		t.Fatal("declined")
	}
	for _, c := range [][2]string{{"6144", "5119"}, {"false", "true"}, {"180", "301"}, {"6144", "null"}} {
		f = setup(t)
		f.fleetQuota = func() string { return quota }
		f.next(t, 1)
		f.next(t, 10, c[0], c[1])
		if strings.Contains(f.ForTurn("a", "disk"), "review") {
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
	r := start(t.Context(), host, path, "darwin", nil)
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
		got := f.ForTurn(session, "build")
		if strings.Contains(got, "review pressure") != want {
			t.Errorf("%s: %q", session, got)
		}
	}
	high := []string{"sprint", "pressure", "6144", "5120"}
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

// valid and invalid are unmodified fixtures from FRIKKern/minmacs@18c16a59.
// daemon follows Sources/Daemon/minmacsd_main.c:81-93 before the first measurements.
func m1(t *testing.T, name string) string {
	t.Helper()
	raw, err := os.ReadFile("testdata/m1/" + name + ".json")
	if err != nil {
		t.Fatal(err)
	}
	return string(raw)
}

func TestChangingOnlyExecutionHostRequiresRebinding(t *testing.T) {
	const a = "11111111-2222-3333-4444-555555555555"
	const b = "11111111-2222-3333-4444-666666666666"
	const daemon = "ac12bc34de56fa781111222233334444"
	raw := []byte(m1(t, "daemon"))
	binding := a + "=" + daemon
	if _, err := decode(raw, BoundHost(a, binding), 1000); err != nil {
		t.Fatal(err)
	}
	if got := BoundHost(b, binding); got != "" {
		t.Fatalf("new enrollment retained the old daemon %q", got)
	}
	if _, err := decode(raw, BoundHost(b, b+"="+daemon), 1000); err != nil {
		t.Fatal(err)
	}
	for _, bad := range []string{daemon, b + "=", b + "=INVALID", b + "=" + daemon + "=other"} {
		if got := BoundHost(b, bad); got != "" {
			t.Errorf("accepted %q as %q", bad, got)
		}
	}
	const normalized = "11111111222233334444666666666666"
	for _, fallback := range []string{"", normalized, "@execution_host_id"} {
		if got := BoundHost(b, fallback); got != normalized {
			t.Errorf("fallback %q returned %q", fallback, got)
		}
	}
}

func TestM1Enrollment(t *testing.T) {
	const enrolled = "11111111-2222-3333-4444-555555555555"
	const daemon = "ac12bc34de56fa781111222233334444"
	raw := m1(t, "daemon")
	for _, binding := range []string{"", "@execution_host_id", "other", "INVALID"} {
		if _, err := decode([]byte(raw), BoundHost(enrolled, binding), 1000); err == nil {
			t.Fatal(binding)
		}
	}
	r := newReader(BoundHost(enrolled, enrolled+"="+daemon), func() ([]byte, error) { return []byte(raw), nil }, func() time.Time { return time.Unix(1000, 0) })
	if r.poll() != pollInterval || !strings.Contains(r.SystemPulse(&Budget{}), "cpu=unknown free=unknown") {
		t.Fatal("enrollment")
	}
	raw = strings.NewReplacer(`"epoch":2`, `"epoch":3`, "2a52f03332f2100012345678abcdef01", "ee8af33b82900011d43a511120d09fac", `"seq":8`, `"seq":1`).Replace(raw)
	if r.poll() != pollInterval {
		t.Fatal("restart")
	}
	raw = m1(t, "valid")
	if r.poll() != stoppedRetry {
		t.Fatal("accepted another host")
	}
	r = newReader(BoundHost("new-enrollment", "new-enrollment=air"), r.read, r.now)
	if r.poll() != pollInterval || r.last.phase != "pressure" || r.last.pressure != "normal" || r.last.quota != "unknown" {
		t.Fatal("re-enrollment")
	}
	if _, err := decode([]byte(m1(t, "invalid")), "air", 1000); err == nil {
		t.Fatal("accepted M1 invalid")
	}
}

func TestM1Boundaries(t *testing.T) {
	raw := golden(t)
	listeners := func(n int) string { return strings.TrimSuffix(strings.Repeat(`[1,"other"],`, n), ",") }
	causes := func(n int) string { return strings.TrimSuffix(strings.Repeat(`["cache",-1],`, n), ",") }
	for _, tc := range []struct {
		from, to string
		valid    bool
	}{
		{`"epoch":7`, `"epoch":18446744073709551615`, true}, {`"seq":418`, `"seq":18446744073709551615`, true},
		{`"epoch":7`, `"epoch":0`, false}, {`"seq":418`, `"seq":0`, false}, {`"seq":418`, `"seq":-1`, false},
		{`"epoch":7`, `"epoch":18446744073709551616`, false},
		{host, `\u0068ost_air_01`, false}, {`"age"`, `"\u0061ge"`, false},
		{`"indexDrops":0`, `"indexDrops":-0`, false}, {`"seq":418`, `"seq":-0`, false},
		{`"swift":1`, `"swift":-0`, false}, {`"lossMiB":18432`, `"lossMiB":-0`, true},
		{`"swift":1`, `"clang":1,"xcodebuild":2,"ninja":1,"make":2,"rustc":3`, true},
		{`"codex":0`, `"gemini":1`, true}, {`"codex":0`, `"other":1`, false},
		{"18432", "-9223372036854775808", true}, {"18432", "-9223372036854775809", false}, {"1985", "9223372036854775808", false},
		{"apfs.MSUPrepareUpdate", "apfs.TimeMachine", true}, {"apfs.MSUPrepareUpdate", "apfs.new", false},
		{`[3170,"vite"]`, listeners(4), true}, {`[3170,"vite"]`, listeners(5), false},
		{`["cache",4505]`, causes(3), true}, {`["cache",4505]`, causes(4), false},
		{"vite", "private", false}, {"worktree", "trash", false}, {"sprint", "busy", false},
		{`"t3db",1907,"warn"`, `"cache",1,"warn"`, false}, {"warn", "over", false},
		{`"ok",2`, `"offline",2`, false}, {`"ok",4`, `"stale",4`, false},
	} {
		changed := strings.Replace(raw, tc.from, tc.to, 1)
		if _, err := decode([]byte(changed), host, ts); changed == raw || (err == nil) != tc.valid {
			t.Errorf("%+v: %v", tc, err)
		}
	}
}

func TestSeparationSleepAndRelevance(t *testing.T) {
	f := setup(t)
	if f.ForTurn("a", "hello") != "" {
		t.Fatal("unrelated greeting")
	}
	f.nowTime = f.nowTime.Add(10 * time.Second)
	f.next(t, 0, "1797282000", "1797282001")
	if f.confirmed {
		t.Fatal("poll delay counted as measurement separation")
	}
	f.next(t, 1)
	if !f.confirmed {
		t.Fatal("measurements ten seconds apart")
	}
	for i := range sessionLimit + 1 {
		f.ForTurn(fmt.Sprint(i), "disk")
	}
	if _, ok := f.sessions["0"]; ok || len(f.sessions) != sessionLimit {
		t.Fatal("session retention")
	}
	slept := f.measured + 62*time.Second
	f.tick = func() time.Duration { return slept }
	f.nowTime = time.Unix(ts-100, 0)
	if got := f.SystemPulse(&Budget{}); got != "Sensor utilgjengelig" {
		t.Fatal(got)
	}
}

func TestMemoryWarningAloneIsNotPressure(t *testing.T) {
	f := setup(t)
	f.next(t, 1, "normal", "critical")
	f.next(t, 10, "normal", "critical")
	if got := f.ForTurn("a", "disk"); strings.Contains(got, "review") || !strings.Contains(got, "quota=unknown") {
		t.Fatal(got)
	}
}

func TestQuotaChangeStartsAtObservation(t *testing.T) {
	for _, reread := range []bool{true, false} {
		f := setup(t)
		f.ForTurn("a", "build")
		f.nowTime = f.nowTime.Add(9 * time.Second)
		f.fleetQuota = func() string { return "critical" }
		if reread {
			f.poll()
		} else {
			f.next(t, 0, "1797282000", "1797282001")
		}
		f.next(t, 2)
		if f.confirmed || f.ForTurn("a", "build") != "" {
			t.Fatalf("backdated quota to an older pulse (reread=%t)", reread)
		}
		f.next(t, 8, "1797282000", "1797282018")
		if f.confirmed {
			t.Fatal("delayed measurement predates the confirmation window")
		}
		f.next(t, 0)
		if !strings.Contains(f.ForTurn("a", "build"), "quota=critical") {
			t.Fatal("missing quota transition after ten seconds")
		}
	}
}

func TestRereadCannotConfirmAfterGapOrQuotaChange(t *testing.T) {
	f := setup(t)
	f.next(t, 10)
	f.err = os.ErrPermission
	f.poll()
	f.err = nil
	f.poll()
	f.next(t, 1)
	if f.confirmed {
		t.Fatal("confirmed across read failure")
	}
	f.fleetQuota = func() string { return "critical" }
	f.poll()
	if f.last.quota != "critical" || f.confirmed {
		t.Fatal("independent fleet update")
	}
	f.nowTime = f.nowTime.Add(10 * time.Second)
	f.poll()
	if f.confirmed {
		t.Fatal("confirmed on identical bytes")
	}
	f.next(t, 0)
	if !f.confirmed {
		t.Fatal("did not confirm distinct measurements")
	}
}
