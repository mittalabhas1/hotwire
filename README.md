# Hotwire

Put the result of any SQL query on your MacBook's Touch Bar.

Drop `.sql` files into the `sql/` folder, tick the ones you want in the menu bar, and Hotwire shows their numbers in the Touch Bar's Control Strip (the area next to volume and brightness), refreshed every few minutes. Tap it to expand every value across the whole Touch Bar.

```
$12.4K ▲8%  ·  Signups 341 ▲2%
```

- **Any query, any value.** One row in, one tile per column out. Revenue, signups, queue depth, error rate, build status: if SQL can return it, it fits.
- **Connects straight to your database.** PostgreSQL, MySQL/MariaDB and SQLite, using the database's own command-line client. No server, no cloud, no third party in the middle.
- **Credentials stay on your Mac.** Passwords live in the macOS Keychain; the rest of a connection sits in a git-ignored file next to your queries.
- **Native and tiny.** Plain Swift with no dependencies.

## Quick start

You need a Mac with a Touch Bar, macOS 13+ and the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone <this repo> && cd hotwire/app
./build.sh --install
```

On first launch Hotwire creates `sql/connections.json` and opens it. Fill in your database, then choose **Set Password** in the menu bar item to save the password in your Keychain. Copy an example query into `sql/` and tick it in the menu.

### Database clients

Hotwire runs the standard client for each database, so install the one you need:

| database | client | install |
|---|---|---|
| SQLite | `sqlite3` | built into macOS |
| PostgreSQL | `psql` (12+) | `brew install libpq` |
| MySQL / MariaDB | `mysql` | `brew install mysql-client` |

## Connections

Connections live in **`sql/connections.json`**. The `sql/` folder is git-ignored (only its `.gitkeep` is committed), so this file never reaches git, and Hotwire sets it to owner-only (`chmod 600`) each time it reads it. **Passwords are not stored in it**: use *Set Password* in the menu bar item and they go into the macOS Keychain.

```json
{
  "default": "main",
  "connections": {
    "main": {
      "type": "postgres",
      "host": "db.yourcompany.com",
      "port": 5432,
      "database": "app",
      "user": "hotwire_readonly",
      "sslmode": "verify-full"
    },
    "local": { "type": "sqlite", "path": "~/data/app.db" }
  }
}
```

| key | |
|---|---|
| `type` | `postgres`, `mysql` or `sqlite` |
| `host`, `port`, `database`, `user` | as usual (`host` defaults to `127.0.0.1`) |
| `sslmode` | PostgreSQL only: `verify-full` (best), `require`, … Remote hosts default to `require`; use `disable` to opt out |
| `path` | SQLite only: path to the database file |
| `read_only` | default `true`: asks the server for a read-only session (see Security) |
| `client` | optional absolute path to `psql` / `mysql` / `sqlite3` |

If you put a `"password"` in the file anyway, Hotwire moves it into the Keychain the next time it reads the file and deletes it from the file.

A query uses the `default` connection unless it says `-- connection: local`. If there is only one connection, it needs no `default`.

## Adding queries

Put `.sql` files in the **`sql/`** folder. Open the Hotwire menu bar item to see every file in it, and **tick the ones you want on the Touch Bar**. New files appear in the menu as soon as you save them. Copy a couple from [`examples/sql`](examples/sql) to start.

A query must return **one row**. Each column becomes a tile:

```sql
-- title: Revenue today
-- strip: revenue
-- format.revenue: currency $
-- label.refund_rate: Refunds
-- format.refund_rate: percent
SELECT
  SUM(amount) AS revenue,
  SUM(amount) FILTER (WHERE created_at < now() - interval '1 day') AS revenue__prev,
  100.0 * COUNT(*) FILTER (WHERE status = 'refunded') / COUNT(*)   AS refund_rate
FROM orders
WHERE created_at >= date_trunc('day', now());
```

Only the first row is used, so aggregate in SQL (or add `LIMIT 1`). Queries are stopped after 30 seconds.

### Display options

Options are `-- key: value` comment lines at the top of the file. All are optional.

| line | effect |
|---|---|
| `-- title: Revenue today` | name shown in the menu (default: the file name) |
| `-- strip: revenue` | column shown on the Control Strip button (default: the first column) |
| `-- connection: local` | which entry of `connections.json` to use |
| `-- format.<col>: <format> [symbol]` | `auto` (default), `integer`, `number`, `currency`, `percent`, `text`; e.g. `currency ₹` |
| `-- label.<col>: Name` | tile label (default: the prettified column name) |
| `-- decimals.<col>: 2` | decimal places for `number`, `currency` and `percent` |
| `-- compact.<col>: off` | full figure (`₹1,23,613`) instead of shortened (`₹1.2L`), for `currency` and `number` |
| `-- url: https://…` | opened when you tap one of this query's tiles |

A column named `<x>__prev` is not shown. It is compared with `<x>` and drawn as a green/red **▲/▼ %**. Columns ending in `_pct` are shown as percentages automatically, and null columns are skipped.

## Settings

`~/.config/hotwire/config.json` is optional (menu: *Edit Settings…*):

```json
{ "number_style": "international", "sql_dir": "~/path/to/queries" }
```

How often queries run (default 5 minutes) is chosen from the menu under *Refresh Every*, not in this file.

`number_style` switches large numbers between international (`1.2M`, `1,203,456`) and Indian (`12.4L`, `12,03,456`). `sql_dir` is only needed if your queries live somewhere other than this repo's `sql/` folder.

## Security

- **Use a read-only database user.** That's the real protection: Hotwire runs whatever SQL is in your files, on a schedule. Hotwire also asks the server for a read-only session (`default_transaction_read_only` on PostgreSQL, `SET SESSION TRANSACTION READ ONLY` on MySQL, `-readonly` for SQLite), but that's a second line of defence, not a substitute. Set `"read_only": false` if a connection pooler rejects it.
- **Passwords are in the Keychain**, saved as device-only items that don't sync to iCloud, and are never written to `connections.json`. Passwords you save with *Set Password* need no prompt, because Hotwire created them. After you rebuild the app, macOS treats it as a new program and asks once more (choose *Always Allow*).
- **Passwords never appear on a command line.** They're handed to `psql`/`mysql` through environment variables, so they don't show in `ps`, and any copy of the password in an error message is replaced with `•••`.
- **Remote PostgreSQL uses TLS by default** (`sslmode=require`). `require` encrypts but doesn't verify the server; prefer `verify-full`. MySQL's client has no equivalent default, so use a VPN or SSH tunnel for remote MySQL.
- `connections.json` still reveals your hosts and usernames, so keep the `sql/` folder out of cloud-synced locations you don't trust.

## How it works

- `DatabaseClient.swift` runs `psql` / `mysql` / `sqlite3` with arguments passed directly (no shell, so file contents can't inject commands), reads the result as CSV/TSV and takes the first row.
- `SystemTouchBar.swift` uses the private `DFRFoundation` / `NSTouchBar` calls that Pock and MTMR also use to add a Control Strip item. They are looked up at runtime, so if a future macOS removes them Hotwire keeps working from the menu bar.
- Hotwire refreshes every N minutes and again after your Mac wakes. If a query fails it keeps the last numbers, dims them and adds ⚠. The error is shown in the menu.
- Because of the private API, Hotwire can't be distributed through the App Store.

## Limitations

- Touch Bar Macs only (2016–2022 MacBook Pros). Other Macs still get the menu bar item.
- The expanded panel isn't scrollable yet, so around six or seven tiles is the practical maximum.
- Only PostgreSQL, MySQL/MariaDB and SQLite are supported so far.

## License

MIT. See [LICENSE](LICENSE).
