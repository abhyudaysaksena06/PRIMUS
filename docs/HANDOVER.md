# PRIMUS handover — 600-team version (200 per track)

This branch (`six-hundred-teams`) is the same platform as `main`, widened to run **up to 200 teams per track —
600 teams, 200 companies**. `main` stays the 150-team event that ran on 20 Nov; this branch is a separate version,
not merged. Everything below is specific to this version.

## What this version changes

1. **The cap on team numbers rises from 50 to 200 per track.** `seed_event` and the squad draw refused anything but
   exactly 50 per track; both now allow 3–200 (a live night still needs at least 50, because the market's depth is
   sized for a real field). Team codes carry three digits past 99 (P100, C100, F100) — the login and the registration
   desk already handle them.
2. **Round 3's draft runs in waves.** Product teams used to pick one at a time, 20 seconds each, and the schedule was
   stretched to fit 20 seconds × the whole field — 67 minutes at 200 teams. The draft now puts a twentieth of the
   field on the clock together (capped at ten), the next wave starting as soon as the one before finishes or times
   out, and stretches the schedule to the number of *waves*. 200 companies draft in about seven minutes. A field of
   60 or fewer keeps a wave of one, i.e. today's exact behaviour. Fairness is unchanged: lowest score picks first,
   statements fill first-come, and a team that misses its turn still gets the least-crowded statement in its sector.

Schema version on this branch: **20261130000064**.

## The SQL, in run order

### A brand-new Supabase project
Run **one file**: [`run-event-sql/full-schema-600-teams.sql`](../run-event-sql/full-schema-600-teams.sql). It is every
migration in order, each in its own transaction, and brings an empty project to schema 20261130000064. It does **not**
create an event. Then run your event file (below).

### An existing database already at an earlier schema
Apply the smaller numbered files in order, starting after whatever the database already has. The run-event files are:

| File | Lifts schema to | What it does |
| --- | --- | --- |
| `16-hiring-guardrails.sql` | 20261128000062 | 60% equity floor, compulsory hiring, open hiring market |
| `17-sealed-crisis.sql` | 20261129000063 | Crisis card sealed until each sub-round's hiring closes |
| `18-bigger-night.sql` | 20261130000064 | 200 teams per track and the wave draft (**this version**) |

Run only the files newer than the database's current `select public.schema_version();`.

### Creating the event (after the schema is in)
```
TEAM_EMAIL_DOMAIN=<your team domain> pnpm event-sql \
  --slug <slug> --name "<name>" --date <YYYY-MM-DD> --teams-per-track 200 \
  --staff <staff.csv> --problems seed/sectors/problem-cards.csv --crises seed/sectors/crisis-cards.csv \
  --domain <your team domain> --app-url https://<your site>
```
This writes `out/<slug>-event.sql` (run it in the SQL editor), `out/<slug>-login-cards.pdf` (print; eight per A4) and
`out/<slug>-logins.txt` (every password — keep private). Teams are placeholders until the registration desk admits and
renames each one, so over-provisioning at 200 is safe.

## Environment (Vercel)

| Variable | Value |
| --- | --- |
| `NEXT_PUBLIC_SUPABASE_URL` | your Supabase project URL |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` | the project's anon key |
| `SUPABASE_SERVICE_ROLE_KEY` | the project's service-role key (secret) |
| `NEXT_PUBLIC_TEAM_EMAIL_DOMAIN` | must equal the `--domain` used above |
| `ANTHROPIC_API_KEY` | required for real AI judging |
| `JUDGE_FAKE` | must be **unset** for real scores (any value ⇒ stub scores) |

## Still on your plate

- Decide the practice-market prize (code: top 3 funds × $50,000) and the Round 3 rank multipliers (code:
  1 / 0.75 / 0.5 / 0.25) if you want them different.
- A per-round score curve with AI outlier flags, and an admin override page for cash/shares/scores, were discussed but
  not built.
- Rotate the Supabase service-role key if it has ever been shared.
- Run `pnpm preflight --slug <slug>` against the deployment before the event: it checks the schema version, a real
  team sign-in, the env and the sign-in rate limit.
