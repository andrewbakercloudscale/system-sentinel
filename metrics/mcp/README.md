# System Sentinel Fleet MCP

**Ask your fleet questions in plain English, from Claude, Cursor or any MCP client.**

- "How is the fleet doing this week?"
- "Who is short of memory?"
- "What is wrong with Thandi's Mac?"
- "Is anything on fire right now?"
- "Which ISP gives our home workers the worst latency this week?"

The assistant picks the right tool, reads the same figures the console shows, and answers with
names, numbers and causes. No dashboards to learn, no queries to write.

- **Read-only.** It only asks the console's API. It cannot change settings, invite people or
  touch a Mac.
- **No new endpoint.** Nothing is opened to the internet. It calls the console's API function
  directly in your AWS account.
- **Your AWS identity.** It signs in with your own AWS CLI profile (or SSO). No password, no API
  key, nothing to install beyond Python 3 and the AWS CLI v2.

For one person's own Mac there is a second MCP server, inside the app: `sentinel-mcp`
("why is my Mac slow?", "what is my network doing?"). It is documented in the app repository's
README, section on the MCP server.

## Tools

| Tool | What it answers |
|---|---|
| `fleet_summary` | Macs, average score and change, struggling Macs, points lost by cause, each office or department, the 10 worst |
| `struggling_macs` | The worst Macs, or the worst for one cause (memory, processor, heat, Wi-Fi, office network, internet, name lookups) |
| `urgent_now` | Macs far below their usual in the last minutes, and apps crashing now |
| `find_mac` | A person's Mac by part of their name or serial |
| `mac_detail` | One Mac: score and causes, worst days, heaviest apps, crashes, process storms, recent changes |
| `apps` | The heaviest apps, the ones crashing on the most Macs, process storms |
| `security_tools` | What each security tool costs the Macs, versions, Macs with two or more |
| `network` | Internet and office network round trip, loss, speed, DNS and Wi-Fi by office or department |
| `isp_performance` | Internet providers compared: for each provider the Macs used, latency (median and worst 5%), packet loss, dropouts per 100 tests, DNS failures per 100 lookups, busiest download and upload (95th percentile of data actually moved, not a speed test), Macs and people. `over_time: true` adds hourly (up to 2 days) or daily figures per provider. `mac` lists each matching Mac's provider, AS number and public IP address, by part of a name, serial, office or provider. Needs app 1.0.26 or later on the Macs. When Macs sent network readings but no provider, adds `macs_without_provider`: how many, how many have an app older than 1.0.26, how many had the lookup blocked or turned off, what to allow on the network, and up to 20 examples |
| `network_diagnostics` | The "Diagnose my network" checks people ran on their Macs, newest first (filter by `serial` or `mac`); `id` reads one in full: summary, the whole report, and a 5-minute download link for a Full check's packet capture |

## How it signs in

With your AWS credentials, like `setup-aws.sh`. It reads the console's session secret and calls its API
function directly with `aws lambda invoke`, so there is no new web address and no password. Python 3 and
the AWS CLI v2 only: nothing to install. The AWS identity needs, on the console's stack:

- `cloudformation:DescribeStackResource`
- `secretsmanager:GetSecretValue` on `SessionSecret`
- `lambda:InvokeFunction` on `ApiFunction`

Anyone with these can already read everything the console shows, so give them only to console admins.

## Questions to try

| Question | Tool it uses |
|---|---|
| "How is the fleet doing this week, and what costs the most points?" | `fleet_summary` |
| "Who is struggling most with Wi-Fi?" | `struggling_macs` |
| "Is anything on fire right now?" | `urgent_now` |
| "What is wrong with Thandi's Mac?" | `find_mac`, then `mac_detail` |
| "Which app crashes on the most Macs?" | `apps` |
| "What does our endpoint protection cost the Macs?" | `security_tools` |
| "Which office has the slowest internet?" | `network` |
| "Which ISP gives our home workers the worst latency this week?" | `isp_performance` |
| "Is Vodacom having a bad day?" | `isp_performance` with `over_time` |
| "Which provider is Thandi on?" | `isp_performance` with `mac` |
| "What did Thandi's network check find?" | `network_diagnostics` |

## Add it

Claude Code:

```bash
claude mcp add sentinel-fleet -- python3 /path/to/metrics/mcp/fleet_mcp.py \
  --profile sentinel-admin --region af-south-1 --stack system-sentinel
```

Claude Desktop (`~/Library/Application Support/Claude/claude_desktop_config.json`):

```json
{ "mcpServers": { "sentinel-fleet": { "command": "python3",
  "args": ["/path/to/metrics/mcp/fleet_mcp.py", "--profile", "sentinel-admin", "--region", "af-south-1", "--stack", "system-sentinel"] } } }
```

With AWS SSO, sign in first (`aws sso login --profile sentinel-admin`); the server reports an expired
session as the tool's error.

Try one tool from Terminal:

```bash
python3 fleet_mcp.py --profile sentinel-admin --region af-south-1 --call fleet_summary '{"days": 7}'
python3 fleet_mcp.py --profile sentinel-admin --region af-south-1 --call isp_performance '{"days": 1, "over_time": true}'
```

Each answer takes a few seconds (the console's own query time); answers repeat from the console's
10-minute cache.
