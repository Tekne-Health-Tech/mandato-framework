# Design 0005 — Content model and editorial flow (E1.1, with the E1.2 hooks)

Status: **Draft (v1)** · 2026-11-29 · Builds on designs 0001 (contracts), 0002 (staff auth) and 0004 (runtime). Owner: architecture backbone. Next step: EGM stage-1 review by Codex (`egm/0005/stage1-codex.md`).

## 1. Problem

The tables for content exist since 0001 (`content_item`, `content_version`, `content_cause`, `media_asset`, `content_media`), and the `content` projection already publishes `content_version` number `published_version`. What is missing is the **flow**: today any holder of `core.content.edit` can `update core.content_item set state = 'published'` through the `edit_update` policy. Nothing enforces draft → review → approval → publication, nothing stops the author approving their own text (RF-P2 only has a row check on `approver_id`), the institutional checker (RF-P4) has nowhere to plug in, and the AI notice (RF-P3, ALECE Res. 792/2026 art. 5 §3) has no field for "the team used AI outside the platform".

The launch on 01/01/2027 needs this for the gabinete of Dra. Mayra: the press advisor writes, the chief of staff or the deputy approves, the portal (E1.5) and the app (E2.1) read the published bundles (E1.3).

## 2. Constraints

- **Only the database enforces the flow.** State, approver and published version change only inside `SECURITY DEFINER` transition functions. `api_rt` loses `UPDATE` on those columns. A client that calls the database directly cannot skip a step.
- **Four eyes (RF-P2).** The approver cannot be the item's author nor the creator of the version being approved. Configurable per tenant only towards *stricter* (e.g. "only `parlamentar` approves `posicionamento`"), never to self-approval.
- **Any edit voids approval.** Saving a new version of an `in_review` or `approved` item sends it back to `draft`.
- **Institutional check (RF-P4)** runs on every submit and again at publish, over the exact version. `block` findings stop the flow; only a holder of `core.content.publish` can override, with a written reason, recorded in audit.
- **AI notice (RF-P3).** `ai_label` is true when the version has `ai_provenance_id` (text from the platform's gateway) **or** the author declared AI use outside the platform. The declaration is a required yes/no on submit, not an optional checkbox. The label is prominent: the first line of the rendered body, not a footer.
- **C1 only.** Content is C1. No citizen data enters this flow. Figures carry `source_id`, `source_url` and `reference_date` (0001 §6.4); a figure without a source blocks submit (the contested-figure rule: the base of every number is explicit).
- **Publishing is outward-facing.** Approve and publish require a TOTP check in the last 15 minutes (`core.recent_totp`), like staff management in 0002.

## 3. State machine

```
            save_version (new n)            submit(check ok | override)
  draft ◄──────────────────────── in_review ◄──────────────── draft
    │  ▲                              │ approve (4 eyes, recent TOTP)
    │  └──── save_version ─────── approved
    │                                 │ publish (recent TOTP, re-check)
    │       ◄──── reopen (keeps live version) ──── published ──withdraw(reason)──► withdrawn
    └─ archive ─► archived ◄──────── archive ◄──────────────────────┘
```

| Function (all `security definer`, `search_path = ''`, each writes one `audit.event`) | Who | From → to | Notes |
| --- | --- | --- | --- |
| `core.content_create(type, title, summary, body_md, figures, causes[], media[], ai_provenance_id, ai_declared)` | `core.content.edit` | — → `draft` | Creates item and version 1; `author_id = auth.uid()` |
| `core.content_save(id, expected_version, …same fields)` | `core.content.edit` | `draft`, `in_review`, `approved` → `draft` | New version `n + 1`; `expected_version` must equal `current_version` (optimistic lock, `409` on mismatch); clears `approver_id` |
| `core.content_record_check(id, n, checker_version, ok, findings jsonb)` | `api_rt` only | — | Stores the result of the E1.2 checker for version `n` (§4) |
| `core.content_submit(id, n, ai_declared boolean, override_reason text)` | author or `core.content.edit` | `draft` → `in_review` | Needs a check row for `n`; if it has `block` findings, `override_reason` is required and the caller must hold `core.content.publish` |
| `core.content_approve(id, n)` | `core.content.publish`, 4 eyes, recent TOTP | `in_review` → `approved` | `n = current_version`; sets `approver_id` |
| `core.content_publish(id, n)` | `core.content.publish`, recent TOTP | `approved` → `published` | Needs a check row for `n` no older than the approval; sets `published_version = n`, `published_at = now()` (kept on republish of a correction); enqueues `core.publish` job |
| `core.content_withdraw(id, reason)` | `core.content.publish` | `published` → `withdrawn` | Enqueues `core.publish`; the projection drops it on the next generation |
| `core.content_reopen(id)` | `core.content.edit` | `published` → `draft` | Keeps `published_version` live (correction flow below) |
| `core.content_archive(id)` | `core.content.publish` | `draft`, `withdrawn` → `archived` | Soft; nothing is deleted |

**Corrections.** A `published` item is frozen: `content_save` refuses it. `core.content_reopen(id)` (`core.content.edit`) moves `published` → `draft` **and keeps `published_version`**, so the public keeps seeing the old version until the correction goes through the whole flow again. The projection condition therefore changes from `state = 'published'` to `published_version is not null and state not in ('withdrawn','archived') and deleted_at is null`. This is a projection contract change: 0001 Appendix B (0.1.2).

## 4. Institutional checker and AI label (E1.2 hooks)

- The checker is the pure library `packages/core-content` (mission E1.2a, mandato-pro#17): `checkInstitutional(draft, rules) → { ok, findings }`. Rules come from a new tenant block `content.institutional` (`campaign_numbers`, `campaign_terms`, `party_acronyms`), schema change in `tenant.schema.json`.
- The API runs it on submit and on publish, then calls `content_record_check` with `checker_version` (package version) and the findings. Findings hold rule, field and a 60-character excerpt of mandate C1 text, never anything else.
- **Residual risk, stated:** the database trusts `api_rt` for the check result; a compromised API could record `ok`. Mitigation: `record_check` is granted to `api_rt` only (not to `authenticated`), and the publish worker (E1.3) re-runs the checker on the exact bundle text before writing it, failing closed.
- `content_version` gains `ai_declared boolean not null default false` (C1). The `content` projection computes `ai_label = (ai_provenance_id is not null or ai_declared)`. The public renderers (portal E1.5, app E2.1) put `labels.ai_assisted` as the first line of the body. Image watermark and social-text export are E1.2b.

## 5. Schema changes (`0006_core.sql`, forward-only)

- `revoke update on core.content_item from api_rt; grant update (deleted_at) …` is **not** granted either: every change goes through §3. `edit_update` policy on `content_item` is dropped; insert policy too (only `content_create` inserts). `content_version`, `content_cause`, `content_media`: insert and update only through the functions; the `edit_*` policies are dropped for them.
- New table `core.content_check` (C1): `content_id`, `n`, `checker_version`, `ok`, `findings jsonb`, `override_reason`, `override_by`, `created_at`; PK (`content_id`, `n`, `created_at`).
- `content_version.ai_declared`.
- Tenant permission `core.content.approve` is **not** added: `core.content.publish` covers approve and publish (0001 seed already gives it to `parlamentar` and `chefe_gabinete`). Optional tenant rule `content.approval.require_role_for_types` (e.g. `{ posicionamento: parlamentar }`) checked inside `content_approve`.
- Grants: functions executable by `api_rt`; nothing for `anon` or `authenticated`.

## 6. API (`packages/core-api`, staff only, `aal2`)

`POST /content`, `PUT /content/:id` (save, `If-Match: <n>`), `POST /content/:id/submit|approve|publish|withdraw|reopen|archive`, `GET /content?state=&type=&cause=` (list: id, type, state, title, updated_at, author), `GET /content/:id` (current version + check + history of versions, no diff in v1). Errors as RFC 9457 problems (`409 version_conflict`, `422 institutional_block`, `403 four_eyes`, `401 recent_totp_required`). Bodies are logged by id only.

## 7. Back-office editor (E1.1c)

The staff web app does not exist yet (`apps/web`, Next.js per spec §3). v1 editor: list by state, Markdown editor with preview, figure rows with required source fields, cause and media pickers, check panel with findings, the AI yes/no on submit, approve/publish buttons that ask for TOTP when stale. Accessible, works on a phone browser (the chief of staff has low tech fluency: one primary action per screen, words not icons). Separate lane because it adds the Next.js dependency (sensitive path).

## 8. Tests (definition of done; each written to fail first)

1. Direct `update core.content_item set state='published'` as `api_rt` fails.
2. Author approving own item fails; creator of version `n` approving fails; a third user passes.
3. `content_save` on `approved` returns it to `draft` and clears `approver_id`.
4. Submit without a check row fails; with `block` findings and no override fails; override by a user without `core.content.publish` fails; override recorded in audit with reason.
5. Publish with a check older than approval fails; publish with stale TOTP fails.
6. Projection: `ai_label` true for provenance, true for `ai_declared`, false otherwise; withdrawn item absent after the next generation; reopened item keeps serving `published_version`.
7. Figure without `source_url` blocks submit.
8. Optimistic lock: two saves with the same `expected_version`, second gets `409`.
9. Audit: every transition writes exactly one event with actor, item id, from/to state, no text body.
10. Demo reset (E0.6) seeds one item in each state with synthetic text.

## 9. Lanes and missions

| Mission | Content | Sensitive | Depends on |
| --- | --- | --- | --- |
| E1.1a | `0006_core.sql`, contract Appendix B (0.1.2), DB tests 1–5, 7–9 | yes (`packages/db`, contracts) | this design Accepted |
| E1.1b | API handlers §6 + API tests | yes (`core-api`, auth-adjacent) | E1.1a |
| E1.1c | `apps/web` shell + editor §7 + Playwright smoke on demo tenant | yes (dependencies) | E1.1b |
| E1.2a | checker library | no | — (mandato-pro#17) |
| E1.2b | tenant `content.institutional`, wiring, AI label render, image watermark, social text | yes (tenant schema) | E1.1b, E1.2a |
| E1.3 | publish worker consuming `core.publish`, re-check, bundles | yes | E1.1a |

## 10. Declared for veto (technical choices, not product direction)

- Override of `block` findings by a publisher with written reason, instead of a hard block. A hard block would stop legitimate texts that quote numbers like "Lei 22" in edge cases the checker misses.
- TOTP within 15 minutes for approve and publish.
- `reopen` keeps the old version live until the correction is published.

## 11. Out of scope

Scheduling a publication for a future time; diff view between versions; comments inside the editor; social-network posting (manual, with the exported text); agenda (E1.4).
