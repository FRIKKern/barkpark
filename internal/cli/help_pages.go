package cli

import "strings"

// help_pages.go is what `--help` prints for every command bp carries itself.
//
// WITH --help NO COMMAND IS CARRIED OUT, by the way Execute is built and not by
// each command's care: it prints a page from here, or the server's own page, and
// never enters the switch that runs a command. A command with no page is told as
// unknown, which TestHelpCarriesNothingOut turns into a red test.

// helpPage is one page and the commands it is for. A command below them that has
// no page of its own gets it too: `bp cloud rollout halt --help` prints
// `cloud rollout`'s.
type helpPage struct {
	paths []string
	print func(out *writer)
}

// usagePage is a usage block that takes where it goes.
func usagePage(usage func(out *writer, toStdout bool)) func(out *writer) {
	return func(out *writer) { usage(out, true) }
}

func lines(text ...string) func(out *writer) {
	return func(out *writer) {
		for _, line := range text {
			out.outf("%s", line)
		}
	}
}

func helpPages() []helpPage {
	return []helpPage{
		{[]string{"agent"}, printAgentHelp},
		{[]string{"attach", "register"}, printRegisterHelp},
		{[]string{"barkparks"}, printBarkparksHelp},
		{[]string{"capabilities"}, lines("usage: bp capabilities [--full] [-o table|json|yaml]",
			"  what the active server offers: its commands, their arguments, and your access")},
		{[]string{"chat"}, printChatHelp},
		{[]string{"chat ls"}, printChatLsHelp},
		{[]string{"chat unarchive"}, printChatUnarchiveHelp},
		{[]string{"chat approve"}, nil}, // the server's command, with the server's page
		{[]string{"chat-host"}, lines(chatHostUsage)},
		{[]string{"cloud"}, printCloudHelp},
		{[]string{"cloud autoupdate"}, printCloudAutoupdateHelp},
		{[]string{"cloud azure"}, printCloudAzureHelp},
		{[]string{"cloud deliveries"}, printCloudDeliveriesHelp},
		{[]string{"cloud deploy"}, printCloudDeployHelp},
		{[]string{"cloud deployments"}, printCloudDeploymentsHelp},
		{[]string{"cloud domain", "cloud domains"}, printCloudDomainHelp},
		{[]string{"cloud hetzner"}, printHetznerHelp},
		{[]string{"cloud hetzner backup", "cloud hetzner backups"}, printHetznerBackupHelp},
		{[]string{"cloud hetzner certificate", "cloud hetzner certificates", "cloud hetzner cert"}, printHetznerCertificateHelp},
		{[]string{"cloud hetzner dns"}, printHetznerDNSHelp},
		{[]string{"cloud hetzner firewall", "cloud hetzner firewalls"}, printHetznerFirewallHelp},
		{[]string{"cloud hetzner floating-ip", "cloud hetzner floating-ips"}, printHetznerFloatingIPHelp},
		{[]string{"cloud hetzner instance", "cloud hetzner instances"}, printHetznerInstanceHelp},
		{[]string{"cloud hetzner load-balancer", "cloud hetzner load-balancers", "cloud hetzner lb"}, printHetznerLoadBalancerHelp},
		{[]string{"cloud hetzner network", "cloud hetzner networks"}, printHetznerNetworkHelp},
		{[]string{"cloud hetzner overview"}, printHetznerOverviewHelp},
		{[]string{"cloud hetzner placement-group", "cloud hetzner placement-groups"}, printHetznerPlacementGroupHelp},
		{[]string{"cloud hetzner primary-ip", "cloud hetzner primary-ips"}, printHetznerPrimaryIPHelp},
		{[]string{"cloud hetzner server", "cloud hetzner servers"}, printHetznerServerHelp},
		{[]string{"cloud hetzner ssh-key", "cloud hetzner ssh-keys"}, printHetznerSSHKeyHelp},
		{[]string{"cloud hetzner storage"}, printHetznerStorageHelp},
		{[]string{"cloud hetzner volume", "cloud hetzner volumes"}, printHetznerVolumeHelp},
		{[]string{"cloud instance", "cloud instances"}, printCloudInstanceHelp},
		{[]string{"cloud members", "cloud member"}, printCloudMembersHelp},
		{[]string{"cloud open"}, printCloudOpenHelp},
		{[]string{"cloud providers"}, printCloudProvidersHelp},
		{[]string{"cloud rollback"}, printCloudRollbackHelp},
		{[]string{"cloud rollout"}, printCloudRolloutHelp},
		{[]string{"cloud site", "cloud sites"}, printCloudSiteHelp},
		{[]string{"cloud site preflight", "cloud sites preflight"}, printCloudSitePreflightHelp},
		{[]string{"cloud status"}, printCloudStatusHelp},
		{[]string{"cloud support", "cloud supports"}, printCloudSupportHelp},
		{[]string{"cloud token", "cloud tokens"}, printCloudTokenHelp},
		{[]string{"cloud update"}, printCloudUpdateHelp},
		{[]string{"cloud usage"}, printCloudUsageHelp},
		{[]string{"cloud verify"}, printCloudVerifyHelp},
		{[]string{"cloud warm-pool"}, printCloudWarmPoolHelp},
		{[]string{"cloud webhook", "cloud webhooks"}, printCloudWebhookHelp},
		{[]string{"cloud workspace", "cloud workspaces"}, printCloudWorkspaceHelp},
		{[]string{"cmux"}, printCmuxHelp},
		{[]string{"cmux dispatch"}, printCmuxDispatchHelp},
		{[]string{"cmux install"}, printCmuxInstallHelp},
		{[]string{"cmux status"}, printCmuxStatusHelp},
		{[]string{"completion"}, printCompletionHelp},
		{[]string{"context"}, func(out *writer) {
			printContextPackHelp(out)
			out.outf("\n")
			printContextMapHelp(out)
		}},
		{[]string{"deploy"}, printDeployHelp},
		{[]string{"dev"}, printDevHelp},
		{[]string{"dev pull"}, printDevPullHelp},
		{[]string{"doctor"}, printDoctorHelp},
		{[]string{"export"}, printExportHelp},
		{[]string{"go-live"}, printGoLiveHelp},
		{[]string{"import"}, usagePage(usageImport)},
		{[]string{"instance"}, printInstanceHelp},
		{[]string{"latency"}, printRouteLatencyHelp},
		{[]string{"launch"}, printLaunchHelp},
		{[]string{"listen"}, printListenHelp},
		{[]string{"login"}, printLoginHelp},
		{[]string{"logout"}, printLogoutHelp},
		{[]string{"make"}, usagePage(usageMake)},
		{[]string{"mcp"}, printMCPServeHelp},
		{[]string{"migrate"}, usagePage(usageMigrate)},
		{[]string{"onramp"}, printOnrampHelp},
		{[]string{"paper"}, usagePage(usagePaper)},
		{[]string{"paper capture"}, usagePage(usagePaperCapture)},
		{[]string{"paper new"}, usagePage(usagePaperNew)},
		{[]string{"paper view"}, usagePage(usagePaperView)},
		{[]string{"provider"}, printProviderHelp},
		{[]string{"seed"}, usagePage(usageSeed)},
		{[]string{"server"}, printServerNounHelp},
		{[]string{"servers"}, lines("usage: bp servers [--kind local|cloud] [-o table|json|yaml]",
			"  list the saved servers; `bp use <name>` makes one active")},
		{[]string{"setup"}, printSetupHelp},
		{[]string{"setup agent"}, printSetupAgentHelp},
		{[]string{"signup"}, printSignupHelp},
		{[]string{"sites"}, printSitesHelp},
		{[]string{"style"}, usagePage(usageStyle)},
		{[]string{"subscribe"}, printSubscribeHelp},
		{[]string{"tasks"}, printTasksBoardHelp},
		{[]string{"team"}, printTeamHelp},
		{[]string{"teams"}, printTeamsHelp},
		{[]string{"tinker"}, tinkerHelp},
		{[]string{"uninstall"}, printUninstallHelp},
		{[]string{"upgrade"}, printUpgradeHelp},
		{[]string{"use"}, lines("usage: bp use [<name|url>] [--force]",
			"  make a saved server the active one; with no name, say which one is active")},
		{[]string{"vercel"}, usagePage(usageVercel)},
		{[]string{"version"}, lines("usage: bp version [-o json|yaml|minimal]",
			"  print the version of bp",
			"  -o minimal    print just the version string")},
		{[]string{"whoami"}, lines("usage: bp whoami [-o json|yaml]",
			"  the active server, workspace and dataset, and which token is used")},
	}
}

// printHelpPage prints the page of the command args names, the longest path that
// has one. It answers false for a command whose page is the server's.
func printHelpPage(out *writer, args []string) bool {
	if args[0] == "doctor" && doctorOnboardingRequested(args[1:]) {
		printOnboardingDoctorHelp(out)
		return true
	}
	pages := map[string]func(out *writer){}
	for _, page := range helpPages() {
		for _, path := range page.paths {
			pages[path] = page.print
		}
	}
	for n := len(args); n > 0; n-- {
		if print, ok := pages[strings.Join(args[:n], " ")]; ok {
			if print == nil {
				return false
			}
			print(out)
			return true
		}
	}
	return false
}
