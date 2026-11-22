# PRIMUS handover — live version (`main`)

This is the version that ran the event. It is the full three-round PRIMUS platform (Build → four crises → the final
problem), with AI judging, a live market, the registration desk and the organiser control panel. Schema version:
**20270109000104**.

For the detailed operating guide see [`docs/DEPLOY.md`](DEPLOY.md) (set-up and run-the-night) and
[`docs/PRIMUS.md`](PRIMUS.md) (how the three rounds are built). This file is the quick map plus the consolidated SQL.

## The SQL, in run order

### A brand-new Supabase project
Run **one file**: [`run-event-sql/full-schema.sql`](../run-event-sql/full-schema.sql). It is every migration in order,
each in its own transaction, and brings an empty project to schema 20270109000104. It does **not** create an event.

### An existing database
Run `supabase db push` (it applies any migrations the database is missing), or paste only the migration files newer
than the database's current `select public.schema_version();`.

### Creating the event
```
TEAM_EMAIL_DOMAIN=<team domain> pnpm event-sql \
  --slug <slug> --name "<name>" --date <YYYY-MM-DD> \
  --staff <staff.csv> --problems seed/sectors/problem-cards.csv --crises seed/sectors/crisis-cards.csv \
  --domain <team domain> --app-url https://<your site>
```
Writes `out/<slug>-event.sql` (run it in the SQL editor), `out/<slug>-login-cards.pdf` (print; eight per A4) and
`out/<slug>-logins.txt` (passwords — keep private). Teams are placeholders until the registration desk admits and
renames each one; only admitted teams can sign in. The desk caps admitted teams per track (`app.track_cap()`, set to
55 on the night) and in total (`app.team_cap()`, 165).

## Environment (Vercel)

| Variable | Value |
| --- | --- |
| `NEXT_PUBLIC_SUPABASE_URL` | Supabase project URL |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` | the project's anon key |
| `SUPABASE_SERVICE_ROLE_KEY` | the project's service-role key (secret) |
| `NEXT_PUBLIC_TEAM_EMAIL_DOMAIN` | must equal the `--domain` used above |
| `ANTHROPIC_API_KEY` | required for real AI judging |
| `JUDGE_FAKE` | must be **unset** for real scores (any value ⇒ stub scores) |

## Checking a deployment

`pnpm preflight --slug <slug>` checks the schema version, a real team sign-in with a card's password, the env and the
sign-in rate limit, and says what to fix. Run it before an event and after any change.

## The other version

A separate branch, `six-hundred-teams`, widens the platform to up to 200 teams per track (600 in all) and runs Round 3's
draft in waves so it still fits the round. It was branched from `main` before the late-November desk-cap and
one-device-per-team changes landed, so it is behind `main`; rebase it onto current `main` before using it. Its own
handover is in `docs/HANDOVER.md` on that branch.
