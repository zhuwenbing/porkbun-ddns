# Porkbun DDNS

`porkbun-ddns.sh` is a small command-line DDNS client for Porkbun. It supports IPv4 and IPv6, uses DNS queries to discover the real public IP (including behind an HTTP proxy), and only calls the API when an address changes.

## Requirements

- Bash 4+
- `curl`
- `dig` (Debian: `bind9-dnsutils`)
- Optional: `jq` for JSON parsing
- Recommended: `flock` (Debian: `util-linux`) for concurrent-run protection

## Install

```bash
install -m 755 porkbun-ddns.sh /usr/local/bin/porkbun-ddns.sh
cp porkbun.conf.example /etc/porkbun.conf
chmod 600 /etc/porkbun.conf
```

Fill in `/etc/porkbun.conf`:

```ini
apikey=YOUR_API_KEY
secretkey=YOUR_SECRET_KEY

domain=example.com
hosts=home,@

# Optional: A,AAAA is the default. Use AAAA for IPv6-only hosts.
types=AAAA
```

`domain` is the root domain. `hosts` can contain:

- a short label such as `home`, which becomes `home.example.com`
- a full hostname inside `domain`
- `@` for the root domain itself

The API key format is validated locally. Keys are never printed in error messages.

## State file

The last successfully updated IPs are stored in `lastIPs`. Default locations:

- `$XDG_STATE_HOME/porkbun-ddns/lastIPs` when `XDG_STATE_HOME` is set
- `/var/lib/porkbun-ddns/lastIPs` when run as root
- `~/.local/state/porkbun-ddns/lastIPs` for a normal user

Use `--state-dir` or `--state-file` to override it, or set `state_file` in the config.

Only `A` and `AAAA` records are handled. Set `types=AAAA` for an IPv6-only host, or `types=A` for IPv4-only. The default is `A,AAAA`.

If a configured type has no usable public address, that record is skipped. If an API update fails, the service exits with code `1`.

## Usage

```bash
porkbun-ddns.sh -c /etc/porkbun.conf
```

Command-line options:

```text
--api-key, -ak <key>
--secret-key, -sk <key>
--domain, -d <domain>
--host, -H <host>
--types <A,AAAA>
--config-file, -c <file>
--state-dir <dir>
--state-file <file>
--force, -f
--quiet, -q
--help, -h
--version, -V
```

Examples:

```bash
# Config file
porkbun-ddns.sh -c /etc/porkbun.conf

# Command line
porkbun-ddns.sh \
  -ak "$PORKBUN_API_KEY" \
  -sk "$PORKBUN_SECRET_KEY" \
  -d example.com \
  -H home -H @

# Force an update even if the cached IP is unchanged
porkbun-ddns.sh -c /etc/porkbun.conf --force
```

The script requires both `curl` and `dig`, and exits with code `9` for invalid arguments or configuration.

Exit codes:

- `0`: all configured records are up to date
- `1`: at least one update failed
- `9`: arguments or configuration error

## Scheduling

Cron:

```cron
*/5 * * * * /usr/local/bin/porkbun-ddns.sh -c /etc/porkbun.conf -q
```

The script uses `flock` when available and will not run two instances concurrently.

Systemd timer example:

```ini
# /etc/systemd/system/porkbun-ddns.service
[Unit]
Description=Porkbun DDNS

[Service]
Type=oneshot
ExecStart=/usr/local/bin/porkbun-ddns.sh -c /etc/porkbun.conf -q
StateDirectory=porkbun-ddns
```

```ini
# /etc/systemd/system/porkbun-ddns.timer
[Unit]
Description=Run Porkbun DDNS every 5 minutes

[Timer]
OnBootSec=1min
OnUnitActiveSec=5min

[Install]
WantedBy=timers.target
```

Enable it with:

```bash
systemctl daemon-reload
systemctl enable --now porkbun-ddns.timer
```

## Notes

- Do not use the same hostname with different record types unless your Porkbun records already exist; this tool updates records, it does not create them.
- For multi-level suffixes such as `example.co.uk`, set `domain=example.co.uk` explicitly.
- API keys are stored only in the config file. Do not pass them on the command line on a shared machine, where they may be visible in process listings.
- The state file only contains public IPs, but it is still written with mode `600`.
- For `@` (root domain), set `domain`; the script calls the API without a subdomain path.
- If `jq` is installed it is used to parse the API response; otherwise a small `sed` fallback is used.

## Changelog

- 2026/12/8: Release v1.2.0
  - Configurable record types via `types=` or `--types`; default `A,AAAA`.
  - IPv6-only hosts can use `types=AAAA` to avoid failing A updates.
  - State file is no longer rewritten when its content is unchanged.
- 2026/12/8: Release v1.1.0
  - Configurable state directory and state file; no longer writes next to the script.
  - Correct domain/subdomain handling, including `@` root records and explicit `domain`.
  - Proper curl timeouts, retries, failure propagation, and exit codes.
  - Concurrent-run protection with `flock`.
  - Config validation, safe argument parsing, and no secret leakage in errors.
  - Optional `jq` parsing; improved logging and `--quiet`/`--force`.
  - Sample config moved to `porkbun.conf.example`; real config is gitignored.
- 2024/12/3: Release v1.0.4
  - Porkbun endpoint changed to `api.porkbun.com`.
- 2024/2/5: Release v1.0.3
  - Configuration file support.
- 2023/11/13: Release v1.0.2
- 2023/6/13: Release v1.0.1
- 2022/5/20: Release v1.0.0
