# Design 0006 — Base module for contacts, interactions and requests

Status: **Proposed** · Builds on [design 0001](0001-core-contracts.md) (contract 0.1.x; C1/C2 classes, `api_rt`, job leases), design 0002 (staff auth) and design 0004 (runtime). Owner: architecture backbone.

## 1. Problem

Organizations that serve the public keep track of who contacted them, what was asked, where it was forwarded and when the person got an answer. The framework has staff identity, roles, audit, job leases and encrypted personal fields, but no shared shape for this record, and no way yet for a module to open its own tables to staff: a module migration may not name `core`, and nothing turns a manifest's roles and permissions into rows. Without both, every instance invents its own tables and applies the personal-data rules (purpose, legal basis, retention, subject rights) unevenly.

## 2. Scope

Structure only: the `tekne.crm` module (schema `mod_crm`), its row-level security, audit triggers, the data-subject hook, and the three framework changes it needs (§3). Everything else is out of scope (§7). The module lives in the demo tenant (`tenants/demo/modules/crm`), the only place the loader reads modules from today.

## 3. Framework changes

- **Staff checks in module SQL.** The migration screen accepts `core.has_permission(…)` and `auth.uid()` in module policies and trigger functions, and nothing else from `core` or `auth`. `core.has_permission` is `SECURITY DEFINER` in core, reads only the caller's claims and role rows, honours a disabled module, and is already granted to `api_rt`. `auth.uid()` lets a policy bind an author or actor column to the caller.
- **Referenceable columns.** `mandato bootstrap` gives each module owner `USAGE` on `core` and `REFERENCES` on `core.app_user(id)` and `core.municipality(ibge_code)` only (Appendix A `ref` columns that this module needs).
- **Manifest sync** (the §7.2 boot step). `mandato bootstrap` writes `module_registry`, the module's roles and permissions, and exactly the role grants its manifest lists. A grant the manifest no longer lists is removed. A manifest may declare roles and permissions only under its own module id; sync refuses any other. A module left out of `tenant.yaml` is disabled: `core.has_role` ignores its roles, and sync removes its grants from every role, core roles included. Disabling is done through `tenant.yaml` and `mandato bootstrap`, not by editing `module_registry`.

## 4. Data model

| Table | Class | Holds |
| --- | --- | --- |
| `contact` | C2 | `pii_name`, `pii_email`, `pii_phone` ciphertext (written by the API with staff keys); `bi_email`, `bi_phone` blind indexes; municipality, `legal_basis` (`consent`, `public_task`, `legal_obligation`), `purpose[]`, `status` (`active`, `erased`). |
| `organization` | C1 | Public bodies, associations, companies: public names only. |
| `contact_organization` | C2 | Link between the two, with its own id. A link can reveal an affiliation, so the audit trail keys it by that id. |
| `consent_record` | C1 | Purpose, channel, given and withdrawn times. A withdrawal cannot be undone. |
| `interaction` | C2 | Channel, time, author (always the caller), encrypted summary. Append-only for staff. |
| `request` | C2 | Category, status (`open`, `forwarded`, `answered`, `closed`), due date, assignee, encrypted detail. |
| `request_event` | C2 | Append-only history of a request, with an encrypted note; the actor is always the caller. |

## 5. Access

| Permission | Lets staff |
| --- | --- |
| `tekne.crm.contact.read` | read every table |
| `tekne.crm.contact.edit` | add and edit contacts, organizations, links and consents |
| `tekne.crm.interaction.write` | add interactions |
| `tekne.crm.request.edit` | open and update requests, add events |
| `tekne.crm.request.assign` | any change to a request's assignee, clearing it included, and any assignee on insert (trigger guard) |
| `tekne.crm.dashboard.read`, `tekne.crm.contact.export`, `tekne.crm.subject_rights`, `tekne.crm.admin` | reserved for the API layer; export and subject rights also require `core.recent_totp('15 minutes')` there |

Module roles: `tekne.crm.attendant`, `tekne.crm.advisor`, `tekne.crm.privacy_officer`; the core roles get the grants listed in `mandato.module.json`. Staff never delete or erase rows, except organization links, and a link removal is audited. No row may be inserted, and no personal field written, that points at an erased contact; the request of an erased contact can still change status.

The data-subject hook is `worker/crm`, with `export(subject_ref, db)` and `erase(subject_ref, db)`. The second argument is the runtime's database handle, which the frozen `export(subject_ref)` / `erase(subject_ref)` of design 0001 §7.1 does not name; the backbone records this as a contract note before 0.1.2. `subject_ref` is one `contact.id`. Both run in the C2 pool inside the job's transaction, under its lease, so their writes are audited with the job as actor.

- **export** returns every row of every `mod_crm` table that references the subject (contact, consents, interactions, requests, request events, organization links), with personal fields still as ciphertext for the API to decrypt for the requester.
- **erase** removes every personal field and blind index, drops organization links, marks the contact `erased`, and keeps the C1 skeleton (ids, dates, categories, statuses) so counts stay true.
- The hook's policies allow reads and only writes that leave the erased end state. It cannot write personal data back or reactivate a contact. **Residual:** the policies do not check that the subject belongs to the job that holds the lease; that needs a core helper exposing the bound job's subject, because a module may not create `SECURITY DEFINER` functions.

`worker_c1` has no access.

## 6. Tests

`packages/db/test/module-crm.sh`, run by `run.sh`, one check per rule:

- manifest sync, grant removal, and refusal of a permission outside the module;
- a module left out of `tenant.yaml` keeps no grant on core roles, and putting it back restores them;
- the lint accepts only `core.has_permission` and `auth.uid()`;
- read and write per permission, with aal2;
- no staff delete or erase, append-only interactions and events, author and actor are the caller;
- the assign guard, clearing included; consent withdrawal is final and not dated in the future;
- writes are audited, and a link is audited by its own id;
- export reads every table of the module, with the hook's own SQL;
- erase needs a C2 lease, runs the hook's own SQL, leaves no personal field, and blocks later staff edits and new rows on the erased contact;
- the hook cannot write personal data back or reactivate a contact.

## 7. Out of scope

Screens, queues, workflows, deadlines, dashboards, notifications, messaging or other integrations, analytics and AI. Retention periods are declared in the manifest but not enforced yet; a future purge nulls personal fields rather than deleting rows. Modules built on top of this one stay outside this repository.
