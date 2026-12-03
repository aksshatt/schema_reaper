# Changelog

## [3.0.0] - 2026-12-03

- Generate each column migration in a separate invocation. Pass `--stage drop` after deploying the model change. Generated filenames match the classes Rails loads.
- Batch PostgreSQL catalog reads across tables. Index checks now account for included columns, access method, validity and composite foreign keys.
- Preserve independent health warnings during deduplication. Use Rails inflections when available and keep column references from unresolved models in shared scope.
- Require recent, distinct active dates for runtime confidence. Report runtime coverage and the latest observation in findings and doctor.
- Keep expired-baseline messages on stderr and compare trend snapshots with matching scan settings.

## [2.2.0] - 2026-11-30

### Changed
- The terminal scan report presents findings by severity, with labeled evidence,
  suggested actions and an explain command for individual findings. Repeated
  findings show their confidence range. Interactive scans display progress
  through database introspection, application scanning and analysis.

### Fixed
- Duplicate-index recommendations preserve indexes referenced by foreign keys,
  account for INCLUDE columns, and exclude invalid indexes from comparisons.
  See [#31](https://github.com/aksshatt/schema_reaper/pull/31).
- **`duplicate_index` no longer weakens a uniqueness guarantee.** A
  `UNIQUE NULLS NOT DISTINCT` index (PostgreSQL 15+) could be flagged as a
  duplicate of a plain unique index on the same column -- dropping it would
  let a second NULL in. Which of the two was flagged came down to their
  names. A unique index is now only dropped in favour of one at least as
  strong, and the NULLS NOT DISTINCT one is kept.
- **`duplicate_index` only pairs indexes that can stand in for each other.**
  Indexes were compared by column names alone, so a btree on a range column
  was flagged as a duplicate of the GiST index behind an `EXCLUDE`
  constraint -- and since 2.1.1 always, as the constraint's index was
  preferred as the one to keep. Dropping it loses the btree's sorted output.
  Two indexes now count as duplicates only with the same access method,
  operator classes, collations and sort options, and only a btree is treated
  as covering its leading prefix.
- **A table another table's foreign key references is no longer reported as
  dead.** `dead_table` suggested a `drop_table` that PostgreSQL refuses while
  the foreign key exists, and `dead_column` likewise flagged a unique column
  only a foreign key references. Inbound foreign keys now count as
  dependents, like views and rules; a self-referencing one does not make its
  own table look used.

## [2.1.1] - 2026-11-27

### Fixed
- **Columns and tables the database itself reads are no longer reported as
  dead.** A column read only by a view, a materialized view, a rule, a
  generated column's expression or an `UPDATE OF` trigger looked unused to
  the code scan, so `dead_column` suggested a `remove_column` that PostgreSQL
  refuses (or that takes the view with it under `CASCADE`). The same went for
  a table only a view or another table's rule uses, and `dead_table`.
  Introspection now reads these dependencies from `pg_depend` -- in one query
  for the whole database, not one per table -- and files any that point at a
  partition under its partitioned parent. `dead_column` and `dead_table` skip
  what they cover, and `always_null_column` / `single_value_column` still
  report the column but name what blocks its removal. Trigger *functions*
  record no column dependencies, so columns they alone touch are still
  invisible. (#30, @mitkush)
- **Indexes that back a constraint are never offered for removal.**
  `unused_index` flagged the index behind an `EXCLUDE` constraint (it is not
  unique, so the existing guard missed it), and `duplicate_index` could pick a
  `UNIQUE` constraint's index over a plain unique index on the same columns.
  In both cases the suggested `remove_index` fails: only dropping the
  constraint removes such an index. `duplicate_index` now keeps the
  constraint's index and flags the plain one. (#30, @mitkush)

## [2.1.0] - 2026-10-14

### Fixed
- **Introspection no longer mixes up same-named objects across schemas.**
  Row counts were read from `pg_class` by name alone, foreign keys were joined
  on constraint name alone (constraint names are only unique per table), and
  the primary-key lookup resolved the table through `search_path`. All three
  are now qualified by schema. Foreign keys are read from `pg_constraint`, so
  composite keys keep their columns together.
- **`ignore.columns` now applies to every column analyzer.** It was only
  honoured by `dead_column`; `always_null_column`, `single_value_column` and
  `missing_fk_index` ignored it.
- **Partitioned tables are reported once, as the parent.** Each partition used
  to appear as its own table -- and, unreferenced by name, got a `dead_table`
  finding. The parent's row count is now summed from its partitions, and its
  indexes' usage from the partitions' indexes, so `unused_index` no longer
  flags every index on a partitioned table (PostgreSQL 12+).
- **Stats-based findings say when they are estimates.** On tables larger than
  ANALYZE's 30,000-row sample, `always_null_column` (0.85 -> 0.7) and
  `single_value_column` (0.6 -> 0.5) lower their confidence and say so, and
  `single_value_column` no longer claims "the same value in every row" for a
  column that also holds NULLs.
- **`missing_fk_index`** finds the referenced table in a non-public table's own
  schema.
- **Runtime `observed_days` no longer depends on line order.** Several
  processes append to one log, so the span is now min..max timestamp rather
  than first..last line.

### Added
- `schemas:` config key to scan PostgreSQL schemas besides `public`. Tables
  outside `public` are reported as `schema.table`; `public` tables keep their
  bare names, so existing baselines and ignore lists still match.
- `sequence_exhaustion` analyzer (CYCLE and descending sequences excluded): a serial/IDENTITY sequence past 50% (medium)
  or 75% (high) of its column type's range -- e.g. an `integer` key fed by a
  bigint sequence.
- `duplicate_foreign_key` analyzer: two FK constraints on the same columns
  referencing the same key, with the same ON UPDATE / ON DELETE, MATCH and
  deferrability (anything else changes behaviour when dropped). A validated
  copy is kept over a NOT VALID one.
- `--only` / `--except` to choose analyzers (custom ones included), and a
  `min_confidence` config key used by every command.
- `generate-migration TABLE --index NAME` (concurrent `remove_index` with
  `disable_ddl_transaction!`; the migration checks at run time whether the
  index is partitioned, which PostgreSQL can't drop concurrently, and drops it
  plainly then) and `generate-migration TABLE` (`drop_table`). The
  `unused_index` / `duplicate_index` fixes say the same for partitioned
  indexes.
- The runtime tracker also samples tables read by executed SQL (`track_sql:`,
  on by default; FROM / JOIN / UPDATE, not INSERT targets, so a write-only
  table can still be found), so a table read only through raw SQL isn't
  reported dead.
- The runtime log rotates to `<path>.1` past `runtime_log_max_bytes` (default
  50 MB), under a file lock so concurrent workers can't rotate twice; both
  generations are read.
- `schema_reaper doctor`: checks the connection, statistics age, tables never
  `ANALYZE`d, query history, replica status, runtime log length, expired
  baseline entries, the schema file and alert config.
- `schema_reaper explain ID` (full or partial id): evidence, confidence,
  reclaim, schema line, baseline status and the `generate-migration` command.
- `# schema_reaper:keep TARGET -- reason` comments in code silence findings.
- `column_scope: model` (opt-in): a column name seen only in a model file
  counts for that model's table and the tables it mentions, not every table.
  Models are identified by their full class path (`Admin::User` is not
  `User`); STI subclasses map to their parent's table (resolved the way Ruby
  resolves the constant), namespaced models to both possible defaults, and
  abstract bases, POROs and concerns stay shared.
- Baseline entries carry an optional reason and expiry (`baseline --reason
  --expires YYYY-MM-DD`); `scan --ci` fails on expired ones again, and passing
  `--reason` / `--expires` renews them. `baseline --prune` drops resolved
  entries without accepting new findings. With `--only` / `--except`,
  `baseline` replaces or prunes only those analyzers' entries. The 2.0
  `{"ids": [...]}` file is still read, and the file keeps an `ids` key
  (unexpired entries) so a 2.0.x gem sharing it still works -- though 2.0.x
  ignores reasons and expiry, and rewrites the file in the old format if it
  runs `baseline`.
- Scheduled reports say what changed since the last one (via `Rails.cache`);
  `config.alert_on = :changes` sends only then. A report only counts as sent
  once a channel accepted it -- a non-2xx webhook response is a failure -- so
  a failed delivery is retried next run instead of suppressed.
- Slack webhooks get a Block Kit summary instead of a Markdown table Slack
  can't render; other receivers keep the full `{"text": ...}` report
  (`config.webhook_format`).
- Gem awareness covers solid_queue, solid_cache, solid_cable, good_job,
  delayed_job_active_record, flipper-active_record, acts-as-taggable-on,
  doorkeeper, noticed, activerecord-session_store, discard, acts_as_list and
  ancestry. Every analyzer now leaves a gem-owned table's columns alone.
- Per-file scan cache (`scan_cache:`), so repeat scans only re-parse changed
  files. Keyed by a SHA-256 digest, so it survives across processes.
- SARIF results point at the defining line in `db/schema.rb` or
  `db/structure.sql` instead of the top of `db/schema.rb`.
- `--color` / `--no-color` works on every command.

### Changed
- Column byte estimates use `pg_stats.avg_width` scaled by the non-NULL share
  when the table has been analysed, instead of a fixed per-type guess (16
  bytes for text/jsonb) that also counted NULLs as full width. An all-NULL
  column is estimated at ~0 bytes.
- `unused_index` evidence notes that `idx_scan` is per server, so indexes used
  only on read replicas look unused on the primary.
- CI tests Ruby 3.4 and 4.0 too, and runs the live introspection specs against
  a PostgreSQL 16 service.

## [2.0.1] - 2026-09-23

### Fixed
- **Report emails now use the app's `ApplicationMailer`.** `SchemaReaper::Mailer`
  was defined while the gem loaded (`Bundler.require`), before the app's
  autoloader could see `app/mailers/application_mailer.rb`, so it always
  inherited `ActionMailer::Base` and sent from the `schema_reaper@localhost`
  placeholder -- which most SMTP relays reject. It is now autoloaded on first
  use, after boot. The install generator's `from:` check now also accepts
  `config.action_mailer.default_options` for apps without an
  `ApplicationMailer`. 2.0.0 workaround: add
  `SchemaReaper::Mailer.default from: "..."` to the initializer.
- **`rake schema_reaper:alert` no longer silently drops the scan on the
  `:async` ActiveJob adapter** (the default before Rails 8). The job ran on a
  thread inside the rake process, which exited first -- so the whenever and
  plain-cron schedules never scanned. The task now runs the scan inline (with
  email delivered immediately) when the adapter is `:async`, and enqueues as
  before otherwise.
- **A missing `pg` gem now gives a clear error.** `pg` is deliberately not a
  runtime dependency (the gem uses the host app's own), but without it the
  scan failed with `NameError: uninitialized constant ...::PG` from the
  connection rescue. It now says to add `gem "pg"`.
- **`min_age_days` in `.schema_reaper.yml` now takes effect.** It was defined
  and documented since 1.0.0 but never read -- `dead_column` used its own
  hardcoded 14-day threshold for trusting runtime data. The analyzer now reads
  the config key (default still 14, so nothing changes unless you set it).

### Changed
- README rewritten around a quickstart, with animated SVG illustrations
  (`docs/assets/`, excluded from the packaged gem) and corrected details on
  scheduling, the manual trigger's cooldown, CI and gem awareness. Diagrams
  for each major section; animations loop with a long hold on the finished
  frame, since GitHub can't start a README image's animation on scroll.
  Documents the `pg` requirement, that only the `public` schema is scanned, and
  that lists in `.schema_reaper.yml` replace their defaults, and what
  `min_age_days` controls.
- The `automation`, `safety` and `ci` section diagrams carry label text meant
  to be read, so they no longer loop a fade in/out -- the reveal plays once
  and holds the finished frame, instead of pulling attention away from the
  text every 12s. The safety timeline's progress line keeps a continuous
  moving-dash accent once grown in, since that's motion, not text.

## [2.0.0] - 2026-09-23

### Added
- **`rails generate schema_reaper:install`** — one-time setup for running
  `schema_reaper` unattended in production, with zero ongoing DevOps
  dependency: a scheduled scan, results delivered automatically, and an
  on-demand manual trigger, none of it gated behind infrastructure a given
  project may not have (Slack, a CI pipeline with prod network access,
  etc.).
  - `SchemaReaper::AlertConfig` / `config/initializers/schema_reaper.rb` —
    where reports go (`emails`, `webhook_url`). Plain committed config, not
    secrets; commented out by default so an unfilled-in initializer is a
    safe no-op.
  - `SchemaReaper::Notifier` — delivers a scan's findings through whichever
    channels are configured. Both fire when both are set (two audiences —
    a dev-facing chat channel and a formal inbox record — not a fallback
    chain). Webhook: a Slack-compatible `{"text": ...}` POST, with a 10s
    timeout so a dead host can't hang a queue worker indefinitely. Email:
    reuses the host app's own ActionMailer setup via `SchemaReaper::Mailer`
    (inherits `ApplicationMailer` when the host app defines one, falls back
    to a placeholder `default from:` otherwise so delivery degrades to a
    normal SMTP rejection instead of a hard crash). Delivery failures are
    logged, never raised, so a flaky endpoint can't fail the scan job.
  - `SchemaReaper::ScanJob` / `rake schema_reaper:alert` — the one job both
    the schedule and the manual trigger enqueue.
  - Generated `app/controllers/schema_reaper_controller.rb` + a route for
    the manual trigger — bearer-token protected via
    `Rails.application.credentials` (decrypted with the `RAILS_MASTER_KEY`
    every Rails app already has, so this introduces zero new production
    configuration), checked with `ActiveSupport::SecurityUtils
    .secure_compare`, and a shared 5-minute cooldown via `Rails.cache` so a
    valid or leaked token can't be POSTed repeatedly to stack up scans
    against production.
  - A schedule entry in whichever of `config/schedule.rb` (`whenever`) or
    `config/schedule.yml` (`sidekiq-cron`) the app's `Gemfile.lock` says it
    has; prints manual instructions instead of guessing when neither gem is
    present. Warns at install time if the Gemfile scopes `schema_reaper` to
    `group: :development` (most production deploy pipelines strip dev/test
    groups) or if no `ApplicationMailer` `default from:` is detected (email
    reports would otherwise silently never arrive).
  - Re-running the generator is safe — every step checks for its own
    marker before writing, so nothing gets duplicated.

  CI/SARIF stays a separate, already-documented path for PR/staging checks
  — this is for production, where GitHub-hosted runners don't have prod
  network access by default.

  Verified against a real booted `Rails::Application` (not just specs):
  the manual-trigger endpoint correctly rejects requests without hitting
  Rails' CSRF protection, a valid token enqueues and a second one within
  the cooldown 429s without enqueuing twice, and wrong-token requests
  during the cooldown still 401 rather than being masked by the lock.
  Reviewed by @aksshatt; three follow-up findings (a stale doc comment, the
  mailer `from:` gap, and the missing rate limit) addressed and verified
  the same way. (#20, mitkush)

## [1.0.16] - 2026-09-22

### Fixed
- **A bare index on a polymorphic `*_id` column alone silently suppressed the
  `missing_fk_index` finding it should have raised.** The check tested the
  generic "is this column indexed at all" before checking whether the column
  was part of a polymorphic pair, so an index on `commentable_id` by itself
  — never sufficient, since Rails always queries the pair together — read as
  "covered" and the analyzer's own doc comment went unenforced. Now gates on
  the composite `(type, id)` check whenever a `*_type` column is present.
  (#17, mitkush)
- **`Postgres#indexes_for` was the one introspection query missing the
  `public`-schema filter** every sibling query (`columns_for`,
  `foreign_keys_for`, `table_names`) already has. In a database with more
  than one schema containing a same-named table, it could pull in and union
  indexes from the wrong table. Verified live against a two-schema database
  with a colliding table name and a planted bogus index. (#17, mitkush)
- **The `SCHEMA_REAPER_TRACK=1` runtime-tracker initializer could crash a
  host app's entire boot**, not just disable the optional feature, on a
  malformed `.schema_reaper.yml` or an unwritable log directory — nothing
  in the initializer was rescued. Now rescues and logs a warning instead.
  (#18, mitkush)
- **`schema_reaper scan --format json` could not distinguish a genuinely
  zero-byte reclaim estimate from an unmeasured one.** `Finding#to_h` read
  the zero-defaulted accessor instead of the raw value, silently flattening
  "unknown" into `0` for every CI/tooling consumer of the JSON output, even
  though every other reporter already preserves that distinction. The
  payload now carries the raw value plus an explicit `reclaim_known` flag.
  Verified live: an unmeasured finding now serializes `reclaimable_bytes`
  as `null` with `reclaim_known: false`. (#18, mitkush)
- **A query-time Postgres error (anything past the initial connection)
  propagated as a raw `PG::Error`** instead of the wrapped `SchemaReaper::Error`
  every other failure path produces, leaking a Ruby backtrace instead of a
  clean CLI error message. `primary_key_for`'s existing fallback-to-nil
  rescue is updated to match. (#18, mitkush)
- Cosmetic: `MigrationGenerator#model` mangled irregular plural table names
  (`addresses` → "Addresse") in the generated migration's comment text;
  `Reporters::Trend#bytes` printed `-0.0 B` instead of `+0.0 B` for a zero
  delta. (#17, mitkush)

## [1.0.15] - 2026-09-18

### Fixed
- **`dead_column` still missed the two gems its own macro-detection feature
  named as motivation.** 1.0.14 added recognition for `has_secure_password`,
  `attr_encrypted`, and Lockbox macro columns, but only the first actually
  worked. `attr_encrypted`'s real default column naming is a *prefix*
  (`encrypted_<attr>`), confirmed against the gem's own
  `attr_encrypted_default_options`; the feature generated a suffix guess
  that never matched it. Lockbox's real macro is `has_encrypted`; the
  feature checked for `lockbox_encrypts`, which is not a method that
  exists in the gem, so it never even fired for genuine Lockbox code.
  Rewritten as a macro-name -> column-template table so each macro's real
  naming shape is expressed explicitly, and dropped an unnecessary
  suffix guess for Rails' native `encrypts` (which stores ciphertext in
  the original column and creates no extra one). Eight new specs cover
  all four macros -- this had no test coverage before. (#15, mitkush)

## [1.0.14] - 2026-09-18

Published directly without a version-bump commit or tag; this entry
reconciles the record after the fact. Confirmed by diffing the
published gem against `main` at the time -- the only difference was the
version string.

### Fixed
- `duplicate_index` respecting uniqueness and partial `WHERE` clauses --
  see 1.0.13's entry for the underlying issue; this release adds the fix.
  (#12, mitkush)
- `dead_column` missing `has_secure_password`, `encrypts`, and
  `attr_encrypted` macro columns -- a virtual attribute like
  `has_secure_password` never has its generated column name
  (`password_digest`) written anywhere in application code, so it looked
  unreferenced. (aksshatt)

### Known issue
- The `attr_encrypted`/Lockbox part of the macro-column fix above does
  not work as intended: it derives a suffix-based column name
  (`<attr>_encrypted`) that does not match `attr_encrypted`'s actual
  default naming (`encrypted_<attr>`, a prefix), and it references a
  `lockbox_encrypts` macro name that does not exist in Lockbox -- the
  gem's real method is `has_encrypted`. `has_secure_password` and Rails'
  native `encrypts` are unaffected and work correctly. Tracked for 1.0.15.

## [1.0.13] - 2026-09-18

### Fixed
- **Expression key columns were silently dropped from an index's column
  list.** `indexes_for` joined `pg_index.indkey` entries against
  `pg_attribute` by `attnum`; an expression column's `indkey` entry is
  `0`, which matches no real column, so the join dropped it instead of
  erroring. An index on `((data ->> 'type')), ((data ->> 'id')), user_id,
  created_at` came back as just `user_id,created_at`, which then made a
  plain index on `:user_id` look like a genuine leading-edge duplicate of
  a key it was not actually a prefix of -- `duplicate_index` recommended
  dropping an index that ordinary `WHERE user_id = ?` lookups depended
  on. Rewritten to use `pg_get_indexdef(indexrelid, column_no, pretty)`,
  which is keyed by column position rather than table attnum and renders
  a plain column and an expression the same way. Also switched the
  internal column separator from `,` to a control byte, since an
  expression can legitimately contain a comma (`COALESCE(a, b)`) that a
  comma-delimited split would have cut in half. (#9, mitkush)
- **A table a gem creates and owns outright could be reported as dead.**
  `dead_table` never consulted `GemAwareness`, so a table only ever
  referenced through a gem's own internal classes -- never named in app
  code -- looked exactly like real dead weight. Confirmed on a real app:
  all of that app's `dead_table` findings were gem-owned tables
  (`active_admin_comments`, `devise_api_tokens`, `friendly_id_slugs`),
  and `drop_table :devise_api_tokens` would have deleted its mobile
  session storage. `GemAwareness.owned_tables` now feeds `dead_table` the
  same way it already fed the `dead_column` exemption. Also added
  `activeadmin` and `devise-api` to the gem map, verified against each
  gem's own migration template. (#10, mitkush)

## [1.0.12] - 2026-09-15

### Fixed
- **`--format markdown` claimed `0 B reclaimable` when the row count was
  unknown.** `Table` learned in 1.0.11 that `reclaimable_bytes` is `nil`
  both when the true value is zero and when the row count has never been
  measured, and that a report should say which. `Markdown` summed the raw
  bytes directly and always printed a total, so on an unanalysed database
  it stated there was nothing to reclaim — the exact claim the 1.0.11 fix
  was written to stop, just in the one format meant for an unattended PR
  comment or CI job summary. The per-row `Reclaims` column had the same
  bug: an unmeasured finding showed `0.0 B`, indistinguishable from one
  that genuinely frees nothing. The summary/unmeasured logic now lives in
  one shared `Reporters::Reclaim` module used by both reporters, so the
  two formats cannot answer the same question differently again. (#7,
  mitkush)

## [1.0.11] - 2026-09-15

Everything below landed after 1.0.10 was cut, so 1.0.10 on RubyGems contains
none of it.

### Fixed
- **Composite index columns were read in table order, not index-key order.**
  `indexes_for` aggregated with `ORDER BY a.attnum` — a column's position in
  the *table* — so `(company_id, email)` came back as `email,company_id`.
  Since `Index#covers?` is a prefix test, this broke `duplicate_index` in both
  directions: it recommended `remove_index` on indexes that are not redundant
  (dropping one would degrade queries on its leading column), and missed
  genuinely redundant ones. `missing_fk_index` read the same corrupted order
  through `indexed?`. Now joins `unnest(indkey) WITH ORDINALITY`. (#1, mitkush)
- **`primary_key_for` returned one arbitrary column of a composite key.** It
  matched `attnum = ANY(indkey)` with no `ORDER BY` and took `.first`, so the
  other key columns looked like ordinary columns to the analyzers and could be
  reported as `dead_column` or `single_value_column` — suggesting you drop part
  of a primary key. Now returns every key column in order; `Table#primary_key?`
  accepts a name or a list. (#1, mitkush)
- **Polymorphic associations were reported as unindexed foreign keys.** A
  `*_id` paired with a `*_type` is only ever queried with the type, so the
  index that matters is the composite `(type, id)` — but `indexed?` only asked
  whether the column led *some* index. Rails apps were told to add an index the
  planner would never use. (#1, mitkush)
- **`dead_table` missed models behind `-ies` tables and route helpers.**
  `referenced?` singularised with `sub(/s\z/, "")`, turning `crm_activities`
  into `crm_activitie`, so `CrmActivity` never matched. Because
  `drop_findings_on_dead_tables` discards every column- and index-level finding
  for a table called dead, one bad `dead_table` silently suppressed everything
  else about that table. Inflection now handles `-ies`/`-sses`/`-xes`, and a
  table name is also matched inside longer identifiers such as
  `admin_crm_activities_path`. (#1, mitkush)
- **Ruby 2.7 was broken despite being the declared floor.** `Config.load`
  called `YAML.safe_load_file`, which arrived in Psych 3.3 (Ruby 3.0), so every
  command crashed for any 2.7 user with a `.schema_reaper.yml`.
  `Console#title` appended to an interpolated string, which is frozen on
  Ruby <= 2.7. (#2, mitkush)
- **`config/database.yml` credentials were not URL-escaped.** A password
  containing `@` made libpq read the rest as the host, reporting
  `could not translate host name "ss@localhost"` — a hostname the user never
  configured. Also, when ERB failed to render (commonly
  `Rails.application.credentials` outside a booted Rails), the resolver fell
  back to parsing the file *un-rendered* and built a connection URL out of
  template text; it now resolves nothing so the real error surfaces. (#1,
  mitkush)
- **An unknown reclaim estimate was printed as `0 B`.** A byte estimate needs a
  row count, and `reltuples = -1` means unknown; `Base#finding` turned that into
  zero, so reports opened with `~0.0 B reclaimable` — "nothing to gain" rather
  than "cannot say". (#4, mitkush)

### Changed
- **`unused_index` is skipped when the database has no query history.**
  `idx_scan = 0` means either "never used" or "this database has answered no
  queries". On a freshly loaded schema the analyzer reported every non-unique
  index — 197 of 266 findings on one app. It now compares cluster-wide
  `idx_scan` against the index count and explains the skip on stderr. (#2,
  mitkush)
- **`missing_fk_index` confidence is tiered by evidence.** A declared FK
  constraint scores 0.9; a `*_id` name with a table it plausibly references
  scores 0.7; a `*_id` name with nothing to reference scores 0.5 and drops to
  `:low`. Previously `voter_id` and `upi_id` were reported as confidently as a
  real constraint, which made `--min-confidence` useless for this analyzer.
  Nothing is dropped. (#3, mitkush)
- **The report says what it contains.** The header now carries the finding
  count, how many tables are affected, and the type breakdown — previously only
  a tally in the footer, 245 lines below on a large report. (#4, mitkush)
- **Findings that differ only in the names they mention are rolled up.** 37
  missing foreign-key indexes spent 111 lines repeating one sentence. They now
  collapse into a single entry that keeps the confidence bar, states the fix as
  a template, and lists every target. Nothing is summarised away, and findings
  whose evidence genuinely differs — every `duplicate_index` names a different
  index pair — stay itemised. 246 lines to 124 on one app. (#5, mitkush)

## [1.0.10] - 2026-09-09

Supersedes 1.0.9, which was published to RubyGems from an incomplete cut and
is missing the fixes below. Use 1.0.10.

### Added
- Automatic database connection in a Rails app. If `database_url:` is not set in
  `.schema_reaper.yml` and `DATABASE_URL` is not in the environment,
  schema_reaper now reads `config/database.yml` — rendering ERB, resolving YAML
  aliases, honouring `SCHEMA_REAPER_ENV` / `RAILS_ENV` (default `development`),
  and handling Rails 6+ multi-database sections. `bundle exec schema_reaper
  scan` works with no setup. PostgreSQL adapters only.
- Connection and missing-config errors now print a one-line `✗` message
  instead of a Ruby backtrace.

### Fixed
- `pg_class.reltuples` is `-1` on PostgreSQL 14+ for a table that has never
  been analysed. It was being treated as a real row count: `dead_table`
  printed "table holds ~-1 row(s)", scored it at the 0.4 "non-empty" level,
  and the reclaimable-bytes estimate went negative. A negative `reltuples` is
  now mapped to "unknown" — the finding drops to 0.5 confidence, the evidence
  says the count is unknown and suggests running `ANALYZE`, and the byte
  estimate stays at 0. Found by running against a real production schema.

### Changed
- Redesigned the terminal report (`scan` / `scan --format table`):
  - one summary line (finding count + total reclaimable),
  - findings grouped under their table, sorted by confidence,
  - a five-cell confidence bar with the percentage, padded severity and
    analyzer name, the target column/index, and the reclaimable size,
  - evidence on one dim `·`-joined line, the fix on a green `→` line,
  - a footer with a severity tally and a per-analyzer breakdown.
- Colour is automatic on an interactive terminal and suppressed when output
  is piped or `NO_COLOR` is set. New `scan --color` / `--no-color` to force it.
- JSON, SARIF and Markdown reporters are unchanged.
- `trend` now prints a readable progress block — finding count and reclaimable
  total with signed deltas since the first and previous run, a list of findings
  newly introduced and resolved, and the snapshot dates — instead of a raw
  `pp` hash dump.
- `baseline` and `generate-migration` print a short titled block with a `✓`
  line and next steps; `generate-migration` spells out the two-step deploy.
- `scan --ci` reports new findings as a `✗` block on stderr with the finding
  ids indented under it.
- The "unused_index skipped / no query history" message is now a single
  formatted `!` notice on stderr.

## [1.0.8] - 2026-09-04

### Fixed
- `missing_fk_index` no longer advises `add_index` on a foreign-key column
  that is NULL in every row of a non-empty table. Indexing an empty column is
  pointless, and `always_null_column` already flags it for removal; the
  higher-confidence `missing_fk_index` finding was previously winning the
  per-column collapse and producing "add an index to this dead column".
  Found by a clean-room run of 1.0.7 against a live database.

## [1.0.7] - 2026-09-04

Correctness fixes to introspection and analyzers, all contributed by @mitkush
and verified against a live PostgreSQL database.

### Fixed
- **Index-key order** (#1). Index columns are now read in real key order via
  `unnest(indkey) WITH ORDINALITY` instead of `attnum` order, so
  `duplicate_index`'s prefix comparison is correct for composite indexes.
- **`unused_index` false positives on quiet databases** (#2). If the whole
  cluster has fewer recorded index scans than it has indexes, there is no
  query history to judge by -- the analyzer now skips with an explanation
  instead of flagging every index as unused.
- **Polymorphic associations in `missing_fk_index`** (#3). A `*_id` column
  paired with a `*_type` column is matched against the composite
  `(type, id)` index Rails actually uses; a bare `*_id` index is no longer
  demanded, and when the pair is unindexed the suggested fix is the composite
  `add_index :t, %i[thing_type thing_id]`.
- **`dead_table` plurals and route helpers** (#5). Tables whose model name
  needs `-y -> -ies` (`categories` -> `Category`) and names referenced only
  through route helpers are recognised as used.
- **Composite primary keys** (#6). Introspection returns every primary-key
  column in key order; `Table#primary_key?` / `#primary_key_columns` let
  analyzers treat each part of a composite key as a key column.

### Changed
- `DatabaseSchema` carries `index_scan_total`; `Table#primary_key` may now be
  an array. Test helpers updated accordingly.

## [1.0.6] - 2026-09-04

### Changed
- Added `mitkush` (mitanshukushwah@gmail.com) as a gemspec author.

## [1.0.5] - 2026-09-04

Fixes found by running the gem against a live PostgreSQL database.

### Fixed
- **Duplicate findings for one object.** When several analyzers flagged the
  same physical column (e.g. `dead_column` + `always_null_column`) or index
  (`unused_index` + `duplicate_index`), each was reported separately *and* its
  reclaimable bytes were counted more than once, inflating the run total.
  Findings are now collapsed to the highest-confidence one per target; the
  others are noted as `also flagged by: ...` in its evidence.
- **`generate-migration` output.** The generated STEP 1 migration contained a
  fragile multi-line string (heredoc line-continuation) that rendered with a
  stray gap. It is now a single clean string. Both files are verified valid
  Ruby.
- **Migration schema version.** Generated migrations now inherit the host
  app's Rails minor version (`ActiveRecord::Migration[X.Y]`) when ActiveRecord
  is loaded, instead of a hard-coded `7.1`.

### Added
- Specs covering target collapsing and migration generation, exercised end to
  end through `Runner` with an injected schema.

## [1.0.4] - 2026-09-04

### Changed
- Rewrote `description` as a single tight paragraph. RubyGems collapses
  description whitespace, so the previous multi-line bulleted text rendered as
  an unreadable blob on the gem page. Full analyzer list and usage stay in the
  README. Link metadata from 1.0.3 unchanged.

## [1.0.3] - 2026-09-04

### Changed
- Richer gem metadata for the RubyGems page: expanded `description` (analyzer
  list, safety model, gem-awareness, reporters), and added `bug_tracker_uri`,
  `documentation_uri`, `wiki_uri` and `funding_uri` (GitHub Sponsors) link
  metadata. No code change.

## [1.0.2] - 2026-09-04

### Changed
- Lowered `required_ruby_version` to `>= 2.7.0` (was `>= 3.1.0`).
  - Rewrote all 40 endless method definitions (`def x = ...`, a Ruby 3.0
    feature) as classic `def ... end`.
  - Added explicit `require "set"` where `Set` / `to_set` are used (autoloaded
    only on Ruby 3.2+).
  - `rubocop` `TargetRubyVersion` set to 2.7; CI matrix now 2.7–3.3.
  - Every `lib/`, `spec/` and `exe/` file verified to parse under Ruby 2.7.0;
    dependency-free modules exercised on a real 2.7 runtime. Runtime deps
    (`prism` >= 2.7, `thor` >= 2.6, `pg`) all support 2.7.
- No behaviour change; 29 specs unchanged.

## [1.0.1] - 2026-09-04

Superseded by 1.0.2 before release. Lowered the floor to `>= 3.0.0` only.

## [1.0.0] - 2026-09-04

First stable release.

### Analyzers
- `dead_column` — schema column never referenced in code; fuses in runtime
  signal when present to break the 0.6 static-only confidence cap.
- `dead_table` — table with no model/query reference and (when known) zero rows.
- `unused_index` — non-unique index with `idx_scan = 0` in `pg_stat_user_indexes`.
- `duplicate_index` — index that is a leading prefix of a wider index.
- `missing_fk_index` — foreign-key / `*_id` column with no covering index.
- `always_null_column` — column with `null_frac = 1.0` in `pg_stats`.
- `single_value_column` — column with one distinct value on a large table.

### Signal
- Postgres introspection now also reads row counts (`pg_class.reltuples`),
  per-column `pg_stats` (`null_frac`, `n_distinct`) and index scan counts.
- Optional runtime tracker: samples ActiveRecord attribute reads into a JSONL
  log; `Runtime::Report` aggregates it and analyzers fuse it in.
- Gem-awareness maps auto-whitelist columns owned by devise, paper_trail,
  audited, friendly_id, activestorage, actiontext, pg_search, ahoy_matey and
  the paranoia family, scoped to tables that actually carry the anchor column.

### Output & workflow
- Reporters: `table`, `json`, `markdown` (PR-comment ready), `sarif` 2.1.0
  (GitHub code scanning).
- Reclaimable-bytes estimate per finding and per run, from row counts.
- `schema_reaper trend` + append-only history log for cleanup burndown.
- `scan --ci` gates only findings absent from `.schema_reaper/baseline.json`;
  `scan --record`, `scan --min-confidence`.
- Whole-dead-table findings suppress their own column/index noise.
- Rails railtie: `rake schema_reaper:scan|baseline|trend`, opt-in runtime
  tracker via `SCHEMA_REAPER_TRACK=1`.
- Custom analyzers loadable through the `require:` config key.

### Not in 1.0 (planned)
- MySQL adapter.
- Mountable dashboard engine.
- Orphan-row and schema-drift analyzers.

## [0.1.0]
- Initial scaffold: `dead_column` static analyzer, table/JSON reporters,
  baseline, staged migration generator.
