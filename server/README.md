# Work Hours sync service

`hours_server.py` is a small HTTP service with a SQLite database (WAL mode). Both Macs keep a
full local copy of the data; this service relays changes between them. The API contract is
[`docs/sync-api.md`](../docs/sync-api.md).

It requires Python 3.9 or newer and only the standard library. It runs on macOS and Linux and
listens on `127.0.0.1:8787` by default.

## Create a token

The service refuses to start without a token. Generate one and keep it readable only by its
owner:

```sh
mkdir -p ~/.config/work-hours
chmod 700 ~/.config/work-hours
(umask 077; /usr/bin/python3 -c 'import secrets; print(secrets.token_urlsafe(32))' \
    > ~/.config/work-hours/token)
```

Use the same token on both Macs. The token is sent as `Authorization: Bearer <token>` and must
never be committed to the repository.

## Run the service

```sh
/usr/bin/python3 server/hours_server.py \
    --db ~/.local/share/work-hours/hours.db \
    --token-file ~/.config/work-hours/token
```

Options:

| Option | Default | Meaning |
|---|---|---|
| `--db PATH` | required | SQLite database file (created if missing, mode `600`) |
| `--host ADDR` | `127.0.0.1` | address to bind; non-loopback addresses are refused |
| `--port N` | `8787` | port to bind |
| `--token-file PATH` | none | file containing the bearer token (trailing whitespace stripped) |
| `--allow-remote` | off | permit binding a non-loopback address |

The token can also come from the `HOURS_TOKEN` environment variable when `--token-file` is not
given. If both are present, `--token-file` wins. Do not expose the service on a public address:
with `tailscale serve`, leave `--host` at its default `127.0.0.1` and do not pass
`--allow-remote`.

The service logs only `METHOD PATH STATUS` per request to stderr; bodies, query strings and tokens
are not logged.

Run the tests with:

```sh
/usr/bin/python3 -m unittest discover -s server
```

## Publish over Tailscale

Keep the service bound to loopback and let Tailscale terminate TLS on the tailnet. On the machine
running the service:

```sh
tailscale serve --bg 8787
```

On older Tailscale versions the equivalent is:

```sh
tailscale serve --bg --https=443 http://127.0.0.1:8787
```

Check and remove the proxy with:

```sh
tailscale serve status
sudo tailscale serve reset
```

The service is then reachable only from devices on your tailnet (subject to your Tailscale ACLs),
for example `https://<machine>.<tailnet>.ts.net/v1/health`.

## Backup

SQLite runs in WAL mode, so while the service is running do not copy only `hours.db`: recent
writes are in `hours.db-wal`. Use SQLite's online backup instead:

```sh
sqlite3 /var/lib/hours/hours.db ".backup '/var/backups/hours/hours-$(date +%F).db'"
```

Without the `sqlite3` command line tool, the standard library works:

```sh
/usr/bin/python3 -c 'import sqlite3, sys
src = sqlite3.connect(sys.argv[1])
dst = sqlite3.connect(sys.argv[2])
src.backup(dst)
dst.close()
src.close()' /var/lib/hours/hours.db /var/backups/hours/hours-backup.db
```

Backup files contain synced records and the same privacy considerations as the live database, so
keep them mode `600` and restrict the backup directory. If the service is stopped, copying
`hours.db`, `hours.db-wal` and `hours.db-shm` together is also safe.

## systemd unit

`hours-server.service` in this folder is a starting unit for Linux. Adjust `User`, `Group`,
`ExecStart` paths and the database/token locations to match the host, then:

```sh
sudo useradd --system --home /var/lib/hours --shell /usr/sbin/nologin hours
sudo install -d -m 700 -o hours -g hours /etc/hours /var/lib/hours
sudo install -m 600 -o hours -g hours token /etc/hours/token
sudo install -d /opt/work-hours
sudo cp -R server /opt/work-hours/server
sudo cp server/hours-server.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now hours-server.service
```

The unit keeps the token in a file (not in the unit or environment) and binds loopback only. Run
`tailscale serve --bg 8787` on the same host to publish it to the tailnet.
