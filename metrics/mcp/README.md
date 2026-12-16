# System Sentinel Fleet MCP

An MCP server for the fleet console, so Claude, Cursor or any MCP client can answer questions such as
"how is the fleet doing this week?", "who is short of memory?", "what is wrong with Thandi's Mac?",
"what did Thandi's network check find?" or "is anything on fire right now?". Read-only: the console API only answers questions.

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
| `network_diagnostics` | The "Diagnose my network" checks people ran on their Macs, newest first (filter by `serial` or `mac`); `id` reads one in full: summary, the whole report, and a 5-minute download link for a Full check's packet capture |

## How it signs in

With your AWS credentials, like `setup-aws.sh`. It reads the console's session secret and calls its API
function directly with `aws lambda invoke`, so there is no new web address and no password. Python 3 and
the AWS CLI v2 only: nothing to install. The AWS identity needs, on the console's stack:

- `cloudformation:DescribeStackResource`
- `secretsmanager:GetSecretValue` on `SessionSecret`
- `lambda:InvokeFunction` on `ApiFunction`

Anyone with these can already read everything the console shows, so give them only to console admins.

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
```

Each answer takes a few seconds (the console's own query time); answers repeat from the console's
10-minute cache.
