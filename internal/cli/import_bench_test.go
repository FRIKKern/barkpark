package cli

import (
	"fmt"
	"io"
	"os"
	"testing"
	"time"
)

// BenchmarkImportBulk measures `bp import` end to end against the in-process
// fake server (task-c3c095c3969e25d2): parse, pack, journal, send, and the
// fake's apply. The fake holds each request for a fixed round trip plus a
// cost per mutation, so the numbers compare the client's write modes under
// one synthetic server model; they are not a measurement of a real Barkpark
// server. The import guide quotes the output of:
//
//	go test ./internal/cli/ -run '^$' -bench BenchmarkImportBulk -benchtime 3x
func BenchmarkImportBulk(b *testing.B) {
	const docs = 20_000
	const rtt, perMutation = 25 * time.Millisecond, 50 * time.Microsecond
	cases := []struct {
		name  string
		model bool
		args  []string
	}{
		{"two-step/c1", true, []string{"--two-step-publish", "--concurrency", "1"}},
		{"direct/c1", true, []string{"--concurrency", "1"}},
		{"direct/c4", true, []string{"--concurrency", "4"}},
		{"direct/c8", true, []string{"--concurrency", "8"}},
		{"direct/c4/client-only", false, []string{"--concurrency", "4"}},
	}
	path := writeImportRows(b, docs, 0, 400)
	for _, tc := range cases {
		b.Run(tc.name, func(b *testing.B) {
			requests := 0
			for i := 0; i < b.N; i++ {
				b.StopTimer()
				dst := newImportFakeServer(b)
				if tc.model {
					dst.delay, dst.perMutation = rtt, perMutation
				}
				out := newWriter(io.Discard, io.Discard)
				b.StartTimer()
				if code := runImport(out, globals{yes: true}, dst.ctx(), append([]string{path, "--no-resume"}, tc.args...)); code != exitOK {
					b.Fatalf("import exit = %d", code)
				}
				b.StopTimer()
				if len(dst.docs) != docs {
					b.Fatalf("target holds %d documents, want %d", len(dst.docs), docs)
				}
				requests = len(dst.requests)
				dst.srv.Close()
			}
			b.ReportMetric(float64(docs)*float64(b.N)/b.Elapsed().Seconds(), "docs/s")
			b.ReportMetric(float64(requests), "requests")
		})
	}
}

// BenchmarkImportSanityAssets measures the asset step of a Sanity tarball
// import against the in-process fake: 200 referenced files of 64 KiB, half of
// them byte-for-byte copies of the other half under other Sanity ids, with
// each upload held 20 ms by the fake. Like BenchmarkImportBulk it compares
// client settings under one synthetic model.
//
//	go test ./internal/cli/ -run '^$' -bench BenchmarkImportSanityAssets -benchtime 3x
func BenchmarkImportSanityAssets(b *testing.B) {
	const files, size = 200, 64 << 10
	var lines []string
	blobs := map[string]string{}
	for n := 0; n < files; n++ {
		sha := fmt.Sprintf("%040x", n+1)
		// File n and file n+files/2 hold the same bytes.
		body := fmt.Sprintf("%d", n%(files/2)) + string(make([]byte, size))
		blobs["images/"+sha+"-10x10.png"] = body
		lines = append(lines, fmt.Sprintf(`{"_id":"post-%d","_type":"post","hero":{"_type":"image","_sanityAsset":"image@file://./images/%s-10x10.png"}}`, n, sha))
	}
	tarball := writeSanityTarball(b, lines, blobs)
	for _, c := range []string{"1", "6"} {
		b.Run("asset-concurrency-"+c, func(b *testing.B) {
			uploads := 0
			for i := 0; i < b.N; i++ {
				b.StopTimer()
				_ = os.Remove(tarball + sanityAssetsSuffix)
				f := newSanityFakeServer(b)
				f.uploadDelay = 20 * time.Millisecond
				out := newWriter(io.Discard, io.Discard)
				b.StartTimer()
				if code := runImport(out, globals{yes: true}, f.ctx(), []string{tarball, "--no-resume", "--asset-concurrency", c}); code != exitOK {
					b.Fatalf("import exit = %d", code)
				}
				b.StopTimer()
				uploads = f.uploadCount()
				f.srv.Close()
			}
			b.ReportMetric(float64(files)*float64(b.N)/b.Elapsed().Seconds(), "files/s")
			b.ReportMetric(float64(uploads), "uploads")
		})
	}
}
