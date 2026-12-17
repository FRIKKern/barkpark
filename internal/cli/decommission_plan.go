package cli

// decommission_plan.go is `bp cloud instance decommission --dry-run` (#27669):
// it reads what a real run would tear down — the box, its registry row and the
// A records the DNS sweep would take — and lists it. It makes NO call that
// changes state: no archive, no delete, no deprovision, and no prompt.

import (
	"context"
	"fmt"
	"strings"

	"github.com/hetznercloud/hcloud-go/v2/hcloud"
)

// decommPlan is what the caller already resolved before the plan reads the
// zone and the registry.
type decommPlan struct {
	fqdn, zone, label string
	server            string // human line for the box; "" when none was found
	ip                string // box address the DNS sweep matches by value
	exclusive         bool   // the address is ours alone, so the sweep goes by value
	archive           bool   // a snapshot would be taken first (hetzner only)
	warning           string // provider banner, echoed into the report
}

// decommDNSPlan lists the A records instTeardownDNS would delete: the
// platform label by name, plus — when the address is exclusively ours — every
// other A record in the zone pointing at it. Read-only.
func decommDNSPlan(ctx context.Context, dns *hcloud.Client, zone, label, ip string, exclusive bool) ([]string, error) {
	rrsets, err := dns.Zone.AllRRSets(ctx, hzZoneRef(zone))
	if err != nil {
		return nil, err
	}
	want := hzRRSetName(label)
	var lines []string
	for _, rr := range rrsets {
		if rr.Type != hcloud.ZoneRRSetTypeA {
			continue
		}
		hit := rr.Name == want
		var values []string
		for _, rec := range rr.Records {
			values = append(values, rec.Value)
			if exclusive && ip != "" && rec.Value == ip {
				hit = true
			}
		}
		if !hit {
			continue
		}
		host := zone
		if rr.Name != "@" {
			host = rr.Name + "." + zone
		}
		lines = append(lines, fmt.Sprintf("%s A %s", host, strings.Join(values, ", ")))
	}
	return lines, nil
}

// runDecommPlan reads the zone and (unless --direct) the registry, then prints
// the plan. Exit 0: a dry run that could read everything succeeded.
func runDecommPlan(out *writer, ctx context.Context, dns *hcloud.Client, cp *cpFleet, direct bool, p decommPlan) int {
	records, err := decommDNSPlan(ctx, dns, p.zone, p.label, p.ip, p.exclusive)
	if err != nil {
		return useError(out, "failed", "decommission "+p.fqdn+" --dry-run: read dns: "+err.Error(), exitGeneric)
	}
	registry := ""
	switch {
	case direct:
		registry = "not touched (--direct)"
	case cp == nil:
		registry = "not touched (no WORKER_TOKEN)"
	default:
		rows, lerr := cp.List()
		if lerr != nil {
			return useError(out, "failed", "decommission "+p.fqdn+" --dry-run: read registry: "+lerr.Error(), exitGeneric)
		}
		if row := cpFindRow(rows, p.label, p.zone, p.ip); row != nil {
			registry = "row " + row.ID + " (" + row.Slug + ")"
		} else {
			registry = "no row found"
		}
	}
	server := p.server
	if server == "" {
		server = "none found"
	}
	archive := "none"
	if p.archive {
		archive = "snapshot of the box is taken first"
	}
	report := map[string]any{
		"ok": true, "dry_run": true, "fqdn": p.fqdn,
		"would_delete": map[string]any{"server": server, "dns": records, "registry": registry},
		"archive":      archive,
	}
	if p.warning != "" {
		report["warning"] = p.warning
	}
	if out.emitStructured(report) {
		return exitOK
	}
	out.outf("dry run — nothing was deleted. decommission %s would:", p.fqdn)
	if p.archive {
		out.outf("  archive:  %s", archive)
	}
	out.outf("  server:   %s", server)
	if len(records) == 0 {
		out.outf("  dns:      no A records found")
	}
	for _, r := range records {
		out.outf("  dns:      %s", r)
	}
	out.outf("  registry: %s", registry)
	out.outf("run again with --yes (or in a terminal) to delete")
	return exitOK
}
