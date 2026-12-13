import DealRadarCore
import Foundation

@main
public struct DealRadarOpsMain {
    public static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let subcommand = args.first else {
            printUsage()
            exit(1)
        }

        let rest = Array(args.dropFirst())
        switch subcommand {
        case "wechat-replay":
            await runWeChatReplay(args: rest)
        case "wechat-cleanup":
            await runWeChatCleanup(args: rest)
        case "recover-logs":
            await runRecoverLogs(args: rest)
        case "recheck-deals":
            await runRecheckDeals(args: rest)
        case "-h", "--help", "help":
            printUsage()
            exit(0)
        default:
            printError("Unknown subcommand: \(subcommand)")
            printUsage()
            exit(1)
        }
    }

    private static func printUsage() {
        let usage = """
        DealRadarOps — Local Database & WeChat Maintenance CLI

        Usage:
          DealRadarOps wechat-replay [--from ISO8601] [--limit N] [--concurrency N] [--write-live]
          DealRadarOps wechat-cleanup [--apply]
          DealRadarOps recover-logs --ids <uuid1,uuid2,...> [--base-url URL] [--model MODEL] [--api-key KEY] [--dry-run]
          DealRadarOps recheck-deals --ids <uuid1,uuid2,...> [--base-url URL] [--model MODEL] [--api-key KEY] [--apply]
        """
        print(usage)
    }

    static func printError(_ message: String) {
        fputs("Error: \(message)\n", stderr)
    }
}
