# Design 0006 — Base module for contacts, interactions and requests

Status: **Proposed** · Builds on design 0001 (contract 0.1.x), design 0002 (staff auth) and design 0004 (runtime). Owner: architecture backbone.

## 1. Problem

Organizations that serve the public keep track of who contacted them, what was asked, where it was forwarded and when the person got an answer. The framework has staff identity, roles, audit, job leases and encrypted personal fields, but no shared shape for this record, and no way yet for a module to open its own tables to staff: a module migration may not name `core`, and nothing turns a manifest's roles and permissions into rows. Without both, every instance invents its own tables and applies the personal-data rules (purpose, legal basis, retention, subject rights) unevenly.

## 2. Scope

Structure only: the `tekne.crm` module (schema `mod_crm`), its row-level security, audit triggers, the data-subject hook, and the two framework changes it needs (§3). No screens, queues, deadlines, dashboards, integrations or AI. The module lives in the demo tenant (`tenants/demo/modules/crm`), the only place the loader reads modules from today.

## 3. Framework changes

- **Staff checks in module SQL.** The migration screen accepts `core.has_permission(…)`, `core.is_staff()` and `core.recent_totp(…)` in module policies and trigger functions. They are `SECURITY DEFINER` in core, read only the caller's claims and role rows, and are already granted to `api_rt`. Any other `core.` name is still refused.
- **Referenceable columns.** `mandato bootstrap` gives each module owner `USAGE` on `core` and `REFERENCES` on `core.app_user(id)` and `core.municipality(ibge_code)` only (Appendix A `ref` columns that this module needs).
- **Manifest sync** (the §7.2 boot step). `mandato bootstrap` writes `module_registry`, the module's roles and permissions, and exactly the role grants its manifest lists. A grant the manifest no longer lists is removed. A module left out of `tenant.yaml` is disabled, so `core.has_role` ignores its roles.

## 4. Data model

| Table | Class | Holds |
| --- | --- | --- |
| `contact` | C2 | `pii_name`, `pii_email`, `pii_phone` ciphertext (written by the API with staff keys); `bi_email`, `bi_phone` blind indexes; municipality, `legal_basis` (`consent`, `public_task`, `legal_obligation`), `purpose[]`, `status` (`active`, `erased`). |
| `organization` | C1 | Public bodies, associations, companies: public names only. |
| `contact_organization` | C1 | Link between the two (ids only). |
| `consent_record` | C1 | Purpose, channel, given and withdrawn times. A withdrawal cannot be undone. |
| `interaction` | C2 | Channel, time, author, encrypted summary. Append-only for staff. |
| `request` | C2 | Category, status (`open`, `forwarded`, `answered`, `closed`), due date, assignee, encrypted detail. |
| `request_event` | C2 | Append-only history of a request, with an encrypted note. |

## 5. Access

| Permission | Lets staff |
| --- | --- |
| `tekne.crm.contact.read` | read every table |
| `tekne.crm.contact.edit` | add and edit contacts, organizations, links and consents |
| `tekne.crm.interaction.write` | add interactions |
| `tekne.crm.request.edit` | open and update requests, add events |
| `tekne.crm.request.assign` | set or change a request's assignee (trigger guard) |
| `tekne.crm.dashboard.read`, `tekne.crm.contact.export`, `tekne.crm.subject_rights`, `tekne.crm.admin` | reserved for the API layer; export and subject rights also require `core.recent_totp('15 minutes')` there |

Module roles: `tekne.crm.attendant`, `tekne.crm.advisor`, `tekne.crm.privacy_officer`; the core roles get the grants in the manifest. Staff never delete or erase rows. The data-subject hook (`worker/crm`, `export` and `erase`) runs in the C2 pool under a job lease: erase removes every personal field and blind index, drops organization links, marks the contact `erased`, and keeps the C1 skeleton so counts stay true. `worker_c1` has no access.

## 6. Tests

`packages/db/test/module-crm.sh`, run by `run.sh`: manifest sync and grant removal; lint still refuses other `core` objects; read and write per permission, aal2 required, disabled module grants nothing; no staff delete or erase; append-only interactions and events; assign guard; consent withdrawal is final; writes are audited; erase needs a C2 lease, leaves no personal field, and blocks later staff edits.

## 7. Out of scope

Screens, workflows, deadlines, notifications, messaging or other integrations, analytics and AI. Modules built on top of this one stay outside this repository.
