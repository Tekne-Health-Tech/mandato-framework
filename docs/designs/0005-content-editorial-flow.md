# Design 0005 — Content model and editorial flow (E1.1, with the E1.2 hooks)

Status: **Accepted (v4)** · 2026-11-29 · Builds on designs 0001 (contracts), 0002 (staff auth) and 0004 (runtime). Owner: architecture backbone. v2 answers the Codex review `egm/0005/stage1-codex.md` (§12); v3 answers the re-check `egm/0005/stage2-codex.md` (§13); v4 closes the two blockers of the final check `egm/0005/stage3-codex.md` (§14). The stopping rule was reached: the implementation review verifies §14 and the stage-3 "verify at implementation" list. Later sections override earlier ones where they differ. The design reviews are kept in the private repository.

## 1. Problem

The tables for content exist since 0001 (`content_item`, `content_version`, `content_cause`, `media_asset`, `content_media`), and the `content` projection publishes `content_version` number `published_version`. What is missing is the **flow**. Today any holder of `core.content.edit` can `update core.content_item set state = 'published'` through the `edit_update` policy. Nothing enforces draft → review → approval → publication. Nothing stops an author approving their own text: RF-P2 has only a row check on `approver_id`. The institutional checker (RF-P4) has nowhere to plug in. The AI notice (RF-P3, a legislative-house rule that AI-assisted texts must say so) has no field for "the team used AI outside the platform".

The first production instance needs this at launch. The press advisor writes, the chief of staff or the deputy approves, and the portal (E1.5) and the app (E2.1) read the published bundles (E1.3).

## 2. Constraints

- **Only the database enforces the flow.** State, approval and the published snapshot change only inside `SECURITY DEFINER` transition functions (§5.1). `api_rt` has no DML on the content tables.
- **The database also decides the institutional check.** The checker that gates the flow runs inside the database, over the exact version text, with rules stored in the database (§4). The API never asserts a check result. This follows design 0002: the API verifies, and the database enforces again.
- **Four eyes (RF-P2).** The approver is `auth.uid()` inside the function. The approver is neither the item's author nor the creator of the version being approved. A tenant can make this stricter, never looser.
- **Any edit voids approval**, and the item goes back to `draft`.
- **The public sees only approved snapshots.** Every field that reaches the projection is versioned. Editing a correction never changes what is live (§3.2).
- **AI notice.** `ai_label` is true when the version has `ai_provenance_id`, or when the author declared AI use outside the platform. The declaration is a required yes or no on submit. No channel may publish the item unless it shows the notice (§4.2).
- **C1 only.** No citizen data enters this flow. Each figure carries `source_id`, `source_url` and `reference_date`. A figure without a source blocks submit, following the contested-figure rule that every number has an explicit base.
- **Publishing faces outward.** Approve, publish, withdraw and override require a TOTP in the last 15 minutes (`core.recent_totp`).

## 3. State machine

```
           save (n+1)                     submit (check ok, or override)
  draft ◄────────────── in_review ◄───────────────────────────── draft
    ▲                       │ approve (4 eyes, recent TOTP)
    ├────── save ────── approved
    │                       │ publish (recent TOTP, fresh check of the same hash)
    ├── reopen ─────── published ──────────────► withdrawn ──► archived
    │  (old snapshot stays live)       withdraw
    └─ archive (only if never published) ─► archived
  withdraw is also allowed from any state while published_version is not null
```

### 3.1 Functions

All functions follow §5.1. Every function first takes `select … for update` on the `content_item` row, then re-checks state, `current_version`, the caller's identity and status, the TOTP and the check, all inside the same transaction. Each writes one semantic `audit.event`; the row-trigger events from 0001 come on top of it.

| Function | Who | From → to | Notes |
| --- | --- | --- | --- |
| `content_create(id, type, fields…)` | `core.content.edit` | — → `draft` | Creates the item and version 1. `type` is fixed for the life of the item. `author_id = auth.uid()` |
| `content_save(id, expected_version, fields…)` | `core.content.edit` | `draft`, `in_review`, `approved` → `draft` | Creates version `n + 1`. `expected_version` must equal `current_version`, otherwise `version_conflict`. Clears `approver_id`, `approved_at` and `approved_check_id`. Refused on `published`, `withdrawn` and `archived` |
| `content_submit(id, n, ai_declared)` | `core.content.edit` | `draft` → `in_review` | Runs `content_check_run(id, n)`. If the check has `block` findings, submit needs an override (§4.1). Figures without a source are a `block` finding |
| `content_override(check_id, reason)` | `core.content.publish`, recent TOTP | — | Stores an immutable override record (§4.1) |
| `content_approve(id, n)` | `core.content.publish`, 4 eyes, recent TOTP | `in_review` → `approved` | `n = current_version`. Sets `approver_id`, `approved_at` and `approved_check_id`, which is the check used by submit |
| `content_publish(id, n)` | `core.content.publish`, recent TOTP | `approved` → `published` | Runs a new check of version `n`. It must have the same `content_sha256` as the approved check and no unresolved `block` finding. Gate of §4.2. Sets `published_version = n` and `last_published_at = now()`; `published_at` is set only the first time. Enqueues `core.publish` |
| `content_reopen(id)` | `core.content.edit` | `published` → `draft` | Keeps `published_version` live. Creates version `n + 1` as a copy to edit |
| `content_withdraw(id)` | `core.content.publish`, recent TOTP | any state with `published_version is not null` → `withdrawn` | Clears `published_version` into `withdrawn_version` and enqueues `core.publish`. The next generation drops the item. Works on a reopened item too |
| `content_archive(id)` | `core.content.publish` | `draft` (never published), `withdrawn` → `archived` | An item that has ever been published must be withdrawn first |

### 3.2 Published snapshot (projection `content` v2)

- Causes and media become per-version, in new tables `content_version_cause (content_id, n, cause_slug)` and `content_version_media (content_id, n, media_id, position)`. `content_save` writes them together with the text. The item-level `content_cause` and `content_media` are frozen: nothing writes them after `0006`, and they are kept only so the migration stays forward-only.
- `type` cannot change after creation.
- The projection reads **only** the version `published_version` and its per-version causes and media. Its row condition is `published_version is not null and deleted_at is null`. Its `updated_at` is `last_published_at`, never `content_item.updated_at`, so editorial activity does not move the bundle.
- `published_at` is kept from the first publication, which also keeps the month partition stable. `last_published_at` orders corrections.
- This is a contract change: 0001 gets Appendix B (contract 0.1.2), `content` gets `projection_version: 2`, and the JSON Schema, the signed demo fixture and `tests/demo-published.test.js` are updated, including a reopened item that still serves the old type, causes and media.

## 4. Institutional check and AI notice (E1.2)

### 4.1 Check inside the database

- `core.institutional_rule` (C0, one row per rule) holds `kind` (`campaign_number`, `campaign_term`, `party_acronym`, `electoral_call`) and `pattern`. The electoral-call phrases are seeded by the migration. The campaign numbers, campaign terms and party acronyms come from the tenant block `content.institutional`, which is a change to the tenant schema. `mandato instance` writes them, and only the operator role can change them.
- `content_check_run(id, n)` is a `SECURITY DEFINER` function that only `content_submit` and `content_publish` call; it has no direct grant. It normalizes the text with `unaccent` and lower-case, applies the rules with word-boundary regexes, and writes one immutable row to `core.content_check`.
- `core.content_check` (C1) has the columns `id uuid`, `content_id`, `n`, `content_sha256`, `rules_sha256`, `checker_version`, `ok` (generated: true when there is no `block` finding), `findings` and `created_at`. `findings` is validated by a `check` constraint: an array of at most 50 items, each `{ rule, field, severity in ('block','warn'), excerpt }` with `length(excerpt) <= 60`. Rows are insert-only, and the current check of a version is the newest by `created_at`.
- `content_sha256` is the hash of the canonical JSON of the version, covering title, summary, body, figures, causes, media ids and `ai_declared`.
- `core.content_override` (C1, insert-only) has the columns `id`, `check_id`, `reason` (at most 500 characters), `by` and `created_at`. The reason lives here and nowhere else. `audit.event` records only the override id, the actor and the transition, because `audit.write` refuses free text by design.
- **Parity with the editor.** The JS library `packages/core-content` (mission E1.2a) gives the editor instant feedback. One shared vector file, `packages/core-content/vectors/institutional-v1.json`, is run by the JS tests and by the database tests. The JS result is advisory only: the database result is the gate.

### 4.2 AI notice, end to end

- `content_version.ai_declared boolean not null default false`. The projection exposes `ai_label` and `ai_label_text`. The text is the tenant's `labels.ai_assisted`, so every channel renders the same words.
- **Publish gate.** `content_publish` refuses an item with `ai_label = true` while the tenant flag `content.ai_label_channels_ready` is false. The operator sets that flag only after E1.5 (portal) and E2.1 (app) pass their renderer tests: the notice is the first visible line of the body, checked by Playwright on the demo tenant. Until then, AI-assisted items can be drafted and approved, but not published.
- **Images.** In the MVP the platform does not generate images. A media asset marked `ai_generated` blocks publish until the image watermark lands (E1.2b).
- **Social text.** The editor's "copy for social" button prepends the notice. This comes with E1.1c, because posting to social networks is done by hand.
- **Wording.** The exact notice text is a question for the gabinete's lawyer, through the form for the legal team. The tenant default is "Conteúdo produzido com apoio de inteligência artificial e revisado pela equipe do mandato."

## 5. Schema changes (`0006_core.sql`, forward-only)

### 5.1 Function rules

Every new function follows these rules:

- `owner to core_owner`;
- `set search_path = pg_catalog, core, pg_temp`, the contract's convention, with every object fully qualified;
- `revoke all on function … from public`;
- `grant execute` only to `api_rt`, except `content_check_run`, which gets no grant at all.

A test reads `pg_proc.proowner`, `proacl` and `proconfig` for each function, and calls each function as every runtime role (`anon`, `authenticated`, `api_rt`, `worker_c1`, `scheduler`, `migrator`) and with no JWT.

### 5.2 Grants and policies

- Revoke `insert`, `update` and `delete` from `api_rt` on `content_item`, `content_version`, `content_cause`, `content_media`, `content_version_cause`, `content_version_media`, `content_check` and `content_override`.
- Drop the `edit_*` policies on these tables. The `staff_read` policies stay.
- `content_check` and `content_override` get `force row level security`, owned by `core_owner`. Staff read them through `staff_read`, with `aal2`.

### 5.3 New columns, tables and seeds

- New columns on `content_item`: `approved_at`, `approved_check_id` (FK to `content_check`), `last_published_at` and `withdrawn_version`.
- New column on `content_version`: `ai_declared`.
- New tables: `content_version_cause`, `content_version_media`, `institutional_rule`, `content_check` and `content_override`.
- New `audit.term` actions: `create`, `save`, `submit`, `override`, `approve`, `reopen` and `archive`. `publish` and `withdraw` already exist.
- Optional tenant rule `content.approval.require_role_for_types`, for example `{ posicionamento: parlamentar }`, checked inside `content_approve`.

## 6. API (`packages/core-api`, staff only, `aal2`)

**Routes:**
- `POST /content`
- `PUT /content/:id` saves the item, with `If-Match: <n>`.
- `POST /content/:id/submit|override|approve|publish|reopen|withdraw|archive`
- `GET /content?state=&type=&cause=` returns a list of id, type, state, title, updated_at and author.
- `GET /content/:id` returns the current version, its latest check, its override if any, and the version history. There is no diff in v1.

**Errors:** returned as RFC 9457 problems: `409 version_conflict`, `422 institutional_block`, `403 four_eyes`, `403 urn:mandato:error:reauth_required` (as in 0002) and `409 ai_label_channels_not_ready`.

**Logging:** the API logs ids only, never bodies. It holds no function that records a check.

## 7. Back-office editor (E1.1c)

The staff web app does not exist yet. Per the spec it will be `apps/web`, on Next.js.

**v1 editor:**
- list by state;
- Markdown editor with preview;
- figure rows whose source fields are required;
- cause and media pickers;
- live advisory check from the JS library, plus the database check result after submit;
- the AI yes or no question on submit;
- approve and publish buttons that ask for the TOTP when it is stale;
- "copy for social" with the notice.

The chief of staff has low tech fluency, so the editor shows one primary action per screen and uses words instead of icons. It works in a phone browser. The editor is a separate lane because it adds the Next.js dependency, which is a sensitive path.

## 8. Tests (definition of done; each written to fail first)

1. **ACL, owner and `search_path`** of every new function, checked from the catalog. Every runtime role and the no-JWT case are refused, apart from the intended grant.
2. **Direct DML refused.** `insert`, `update` and `delete` as `api_rt`, `authenticated` and `worker_c1` fail on every content table.
3. **Identity checks.** The full matrix of invalid transitions. A suspended or removed user is refused, and so is a user at `aal1`. A stale TOTP is refused, and so is one dated in the future.
4. **Four eyes.** The author approving is refused. The creator of version `n` approving is refused. A third user passes.
5. **Concurrency** in two sessions: save against approve, approve against publish, reopen against publish, and two saves with the same `expected_version`. Each case ends in one consistent state or a clean `version_conflict`.
6. **Check.**
   - A submit with `block` findings and no override is refused.
   - An override by a user without `core.content.publish` is refused.
   - `audit.event` holds the override id, not the reason.
   - A publish is refused when the text changed after approval (hash mismatch).
   - The JS and SQL checkers agree on every shared vector.
7. **Snapshot.** A reopened item keeps serving its old text, type, causes and media until the correction is published. `published_at` does not change on republish, and the month partition stays the same.
8. **Withdraw** works from `published` and from a reopened `draft`. The next generation drops the item.
9. **AI notice.**
   - `ai_label` is true for content with AI provenance, true when `ai_declared`, and false otherwise.
   - Publish is refused while channels are not ready.
   - An `ai_generated` media asset blocks publish.
   - The renderer test lives in E1.5 and E2.1.
10. **Figures.** Each of `source_id`, `source_url` and `reference_date` missing, empty or of the wrong type, and a malformed `figures` array, blocks submit.
11. **Demo reset** (E0.6) seeds one item in each state, including one that was reopened, using synthetic text.

## 9. Lanes and missions

| Mission | Content | Sensitive | Depends on |
| --- | --- | --- | --- |
| E1.2a | JS checker library plus the shared vector file | no | — |
| E1.1a | `0006_core.sql`, the in-database checker, Appendix B, projection v2, fixture, DB tests 1–11 | yes (`packages/db`, contracts) | this design Accepted; E1.2a vectors |
| E1.1b | API handlers (§6) and API tests | yes (`core-api`) | E1.1a |
| E1.1c | `apps/web` shell, the editor (§7), "copy for social", Playwright smoke | yes (dependencies) | E1.1b |
| E1.2b | Image watermark and tenant `content.institutional` wiring in `mandato instance` | yes (tenant schema) | E1.1a |
| E1.3 | Publish worker consuming `core.publish` into bundles | yes | E1.1a |

## 10. Declared for veto (technical choices, not product direction)

- A publisher can override a `block` finding with a written reason, instead of a hard block.
- A TOTP from the last 15 minutes is required for approve, publish, withdraw and override.
- `reopen` keeps the old version live until the correction is published.
- AI-assisted items cannot be published until the portal and the app show the notice.

## 11. Out of scope

- Scheduled publication.
- A diff view between versions.
- Comments inside the editor.
- Automatic posting to social networks.
- The agenda (E1.4).

## 12. Answers to the stage-1 review (`egm/0005/stage1-codex.md`)

| # | Finding | v2 |
| --- | --- | --- |
| B1 | Owner and ACL of the functions | §5.1, test 1 |
| B2 | `api_rt` can forge the check | Check runs inside the database (§4.1); there is no function that records a check |
| B3 | Check after approval cannot be implemented | `approved_at`, `approved_check_id`, and the hash comparison at publish (§3.1) |
| B4 | Transitions are not serialized | `for update` and re-validation in every function (§3.1), test 5 |
| B5 | Reopen leaks type, causes and media | Per-version causes and media, fixed `type`, projection reads only the snapshot (§3.2) |
| B6 | No urgent withdraw after reopen | Withdraw from any state while a version is live; archive needs withdraw first (§3.1), test 8 |
| B7 | Override reason in audit | `content_override` holds the reason; audit holds the id (§4.1) |
| B8 | No end-to-end gate for the AI notice | Publish gate on channel readiness, `ai_generated` media block, social copy, wording to the lawyer (§4.2) |
| S9 | Residual grants and RLS | §5.2, test 2 |
| S10 | Projection bump | `projection_version: 2`, fixture and tests (§3.2) |
| S11 | Unbounded `content_check` | Closed shape, limits, `ok` generated, insert-only (§4.1) |
| S12 | Security test matrix | §8 tests 1–3, 5, 6 |
| S13 | Audit vocabulary | Listed and seeded (§5.3) |
| S14 | `published_at` | Kept from the first publication; `last_published_at` added (§3.2) |
| N15–N17 | Notes | `auth.uid()` inside the function; contract `search_path` with full qualification; snapshot base kept |

## 13. v3: answers to the stage-2 re-check (`egm/0005/stage2-codex.md`)

### 13.1 Media snapshot and media writes (open 5, 9, new B6)

- `content_version_media` stores a **copy** of every projected media field at save time: `media_id`, `position`, `storage_key`, `variants`, `width`, `height`, `sha256`, `bytes`, `alt_text`, `ai_generated`. The projection reads this copy, never `media_asset`. A later change to `media_asset` cannot alter a live bundle. Storage keys are content-addressed (`sha256`), so the stored object behind a snapshot never changes.
- `media_asset` gains `ai_generated boolean not null default false`. It is set once at upload by `core.media_register(id, …, ai_generated)` and is immutable afterwards (trigger). Existing rows are backfilled as `false`, and audit logs the column like the others.
- `api_rt` loses `insert`, `update` and `delete` on `media_asset` too. `media_register` inserts. `media_retire(id)` sets `deleted_at`, which hides the asset from new saves but does not touch live snapshots. Pulling a live image means withdrawing the item.

### 13.2 Current check and override protocol (open 11, new B1)

- The item keeps explicit references: `submitted_check_id`, `approved_check_id` and `published_check_id`. There is no "newest by time" rule. Lists order by `(created_at, id)`.
- **Override protocol:**
  1. When `content_submit` finds `block` findings, it **commits** the check, leaves the item in `draft`, and returns `422 institutional_block` with the `check_id`.
  2. `content_override(check_id, reason)` stores the override bound to that check's `(content_id, content_sha256, rules_sha256)`.
  3. A second `content_submit` runs a new check. It passes when every `block` finding is covered by an override with the same `content_sha256` and `rules_sha256`.
  4. `content_publish` does the same. Any edit or rule change produces new hashes and voids the override.

### 13.3 Settings the database reads (new B2, open 8)

New table `core.content_setting` (C0, one row, `id = true`, owner `core_owner`, forced RLS, read by `api_rt` and `worker_c1`, written only by `migrator` through `mandato instance sync` from `tenant.yaml`). Its columns:

| Column | Meaning |
| --- | --- |
| `ai_label_text` | from `labels.ai_assisted` |
| `ai_label_text_approved` | `content.ai_label.legal_approved`, set by the operator after the gabinete's lawyer approves the wording |
| `ai_label_channels_ready` | `content.ai_label.channels_ready`, set after the E1.5 and E2.1 renderer tests pass |
| `require_role_for_types` | `jsonb` |
| `rules_sha256` | hash of the active rule set |

The tenant's campaign numbers, campaign terms and party acronyms become `institutional_rule` rows with `source = 'tenant'`, which the same sync replaces as a whole. The migration seeds the rows with `source = 'core'`.

**When the configuration is absent:** the row exists with both flags `false`, an empty label text and only the core rules. Under those settings, AI-assisted items cannot be published, and everything else can.

**Publish gate for AI items:** publish requires `ai_label_text_approved and ai_label_channels_ready`.

### 13.4 Full contract for the new tables (open 9, new B3)

Each of the five new tables follows the 0001 contract:

- owner `core_owner`;
- a class comment, which `check_columns` validates;
- `force row level security` with an `owner_all` policy;
- staff read through `staff_read` (aal2);
- `worker_c1` read on the tables the publish worker needs (`content_version_cause`, `content_version_media`, `content_setting`);
- the 0001 audit triggers;
- no DML for `api_rt`.

| Table | Class |
| --- | --- |
| `content_version_cause` | C1 |
| `content_version_media` | C1 |
| `institutional_rule` | C0 |
| `content_check` | C1 |
| `content_override` | C1 |

A catalog test checks owner, comment, RLS flags, policies and grants for every table, using the same harness as `packages/db/test/grants.sh`.

### 13.5 Migration backfill (new B4)

The backfill runs inside `0006_core.sql`, in the same transaction, before the projection switch:

1. Set `last_published_at = published_at` where `published_version is not null`.
2. Copy `content_cause` into `content_version_cause`, and `content_media` joined to `media_asset` into `content_version_media`, for every existing version.
3. Compare the counts before and after. Raise, and abort the migration, on any difference.

A test builds a database at `0005`, inserts a published item with causes and media, migrates, and checks that the v2 bundle equals the v1 content.

### 13.6 Text folding without extensions (new B5)

No `unaccent`. `core.fold_text(text)` is an `immutable` SQL function. It applies `lower()` and then a fixed `translate()` map for Portuguese diacritics (áàâãä éêë íï óôõö úü ç and their upper-case forms). The shared vector file covers every mapped character. A clean-bootstrap test (`0001` to `0006` on an empty database) runs in CI.

### 13.7 Remaining should-fix

- **Tests added to §8 (open 12):**
  - a direct call to `content_check_run` and to `content_override` from every role;
  - stale `rules_sha256` and wrong-version checks;
  - `update` and `delete` on `content_check` and `content_override`;
  - mutation of `media_asset` after publish, where the bundle stays unchanged;
  - the clean-bootstrap test;
  - the backfill test.
- **Rollout of projection v2 (new S3):** the first generation with `projection_version: 2` also raises `min_app_version` in the manifest to the first app build that reads v2. The manifest test checks that a v2 bundle never ships with the old minimum.
- **Error and identifier fixes:** `reauth_required` (new S1), `content_create(id, …)` (new S2), and the full figure tests (new S4) are already folded into §3.1, §6 and §8.

## 14. v4: the two blockers of the final check (`egm/0005/stage3-codex.md`)

### 14.1 Submit with block findings does not raise

`content_submit(id, n, ai_declared)` returns `(accepted boolean, check_id uuid)`, and it never raises because of findings.

- **Uncovered `block` findings:** the function inserts the check, leaves the item in `draft` and returns `(false, check_id)`. `withRequest` (0002 §7) commits the transaction, and the handler answers `422 institutional_block` with `check_id`. The check row therefore survives, and the override can reference it.
- **Clean check, or one fully covered by overrides:** the item moves to `in_review` and the function returns `(true, check_id)`.
- **Raising:** the function raises, and everything rolls back, only for real errors: wrong state, version conflict, permission, or the TOTP check.

`content_publish(id, n)` follows the same pattern and returns `(published boolean, check_id uuid)`. A test checks that the check row of a refused submit is still visible to the next transaction.

### 14.2 SQL contract of the new structures (0001 §4.2)

Every table has the standard `created_at timestamptz not null default now()` and `updated_at timestamptz not null default now()`, with `updated_at` set by trigger. Primary keys are `uuid`, generated by the application, unless a table below says otherwise.

`core.content_version_cause` (C1)

| Column | Type | Null | Default | Key / notes |
| --- | --- | --- | --- | --- |
| `content_id` | `uuid` | N | | PK part; FK (`content_id`, `n`) → `content_version` on delete restrict |
| `n` | `int` | N | | PK part |
| `cause_slug` | `text` | N | | PK part; FK `cause.slug` on delete restrict |

`core.content_version_media` (C1)

| Column | Type | Null | Default | Key / notes |
| --- | --- | --- | --- | --- |
| `content_id` | `uuid` | N | | PK part; FK (`content_id`, `n`) → `content_version` on delete restrict |
| `n` | `int` | N | | PK part |
| `media_id` | `uuid` | N | | PK part; FK `media_asset.id` on delete restrict |
| `position` | `smallint` | N | `0` | `check (position >= 0)`; unique (`content_id`, `n`, `position`) |
| `storage_key` | `text` | N | | copy |
| `variants` | `jsonb` | N | `'[]'` | copy; `check (jsonb_typeof(variants) = 'array')` |
| `width` | `int` | Y | | copy |
| `height` | `int` | Y | | copy |
| `sha256` | `text` | N | | copy; `check (sha256 ~ '^[0-9a-f]{64}$')` |
| `bytes` | `int` | N | | copy; `check (bytes > 0)` |
| `alt_text` | `text` | N | `''` | copy |
| `ai_generated` | `boolean` | N | | copy |

`core.institutional_rule` (C0)

| Column | Type | Null | Default | Key / notes |
| --- | --- | --- | --- | --- |
| `id` | `uuid` | N | | PK |
| `kind` | `text` | N | | `check in ('campaign_number','campaign_term','party_acronym','electoral_call')` |
| `pattern` | `text` | N | | `check (length(pattern) between 1 and 80)`; stored already folded by `fold_text` |
| `source` | `text` | N | | `check in ('core','tenant')`; unique (`kind`, `pattern`) |

`core.content_check` (C1, insert-only)

| Column | Type | Null | Default | Key / notes |
| --- | --- | --- | --- | --- |
| `id` | `uuid` | N | | PK |
| `content_id` | `uuid` | N | | FK (`content_id`, `n`) → `content_version` on delete restrict |
| `n` | `int` | N | | |
| `content_sha256` | `text` | N | | `check (~ '^[0-9a-f]{64}$')` |
| `rules_sha256` | `text` | N | | same check |
| `checker_version` | `text` | N | | `check (length <= 32)` |
| `findings` | `jsonb` | N | `'[]'` | `check (core.findings_ok(findings))`: an array of at most 50 items, closed keys, `length(excerpt) <= 60` |
| `ok` | `boolean` | N | | `generated always as (not jsonb_path_exists(findings, '$[*] ? (@.severity == "block")')) stored` |

`core.content_override` (C1, insert-only)

| Column | Type | Null | Default | Key / notes |
| --- | --- | --- | --- | --- |
| `id` | `uuid` | N | | PK |
| `check_id` | `uuid` | N | | FK `content_check.id` on delete restrict; unique |
| `content_id` | `uuid` | N | | FK `content_item.id` on delete restrict |
| `content_sha256` | `text` | N | | copied from the check |
| `rules_sha256` | `text` | N | | copied from the check |
| `reason` | `text` | N | | `check (length(reason) between 10 and 500)` |
| `by` | `uuid` | N | | FK `app_user.id` on delete restrict; `auth.uid()` inside the function |

`core.content_setting` (C0, one row)

| Column | Type | Null | Default | Key / notes |
| --- | --- | --- | --- | --- |
| `id` | `boolean` | N | `true` | PK; `check (id)` |
| `ai_label_text` | `text` | N | `''` | `check (length <= 200)` |
| `ai_label_text_approved` | `boolean` | N | `false` | |
| `ai_label_channels_ready` | `boolean` | N | `false` | |
| `require_role_for_types` | `jsonb` | N | `'{}'` | `check (jsonb_typeof = 'object')` |
| `rules_sha256` | `text` | N | | recomputed by the sync |

**New columns on existing tables:**

| Table | Column | Type | Null | Default | Notes |
| --- | --- | --- | --- | --- | --- |
| `content_item` | `approved_at` | `timestamptz` | Y | | `check ((approver_id is null) = (approved_at is null))` |
| `content_item` | `submitted_check_id` | `uuid` | Y | | FK `content_check.id` on delete restrict |
| `content_item` | `approved_check_id` | `uuid` | Y | | FK `content_check.id` on delete restrict |
| `content_item` | `published_check_id` | `uuid` | Y | | FK `content_check.id` on delete restrict |
| `content_item` | `last_published_at` | `timestamptz` | Y | | `check ((published_version is null) or (last_published_at is not null))` |
| `content_item` | `withdrawn_version` | `int` | Y | | |
| `content_version` | `ai_declared` | `boolean` | N | `false` | |
| `media_asset` | `ai_generated` | `boolean` | N | `false` | immutable by trigger |

**Security matrix for all six new tables:**
- owner `core_owner`;
- class comments;
- `force row level security`;
- an `owner_all` policy;
- the 0001 audit triggers;
- `staff_read` for `api_rt`, at `aal2`;
- `worker_c1` read on `content_version_cause`, `content_version_media` and `content_setting`.

No role has DML on these tables, except two writers:
- `migrator` writes `content_setting` and `institutional_rule`, granted by `0006` and used only by `mandato instance sync`;
- the `SECURITY DEFINER` functions write everything else.

The catalog test covers all six tables and the eight new columns.
