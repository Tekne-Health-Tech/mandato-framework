-- tekne.crm 0.1.0: contacts, organizations, interactions and requests (design 0006). Runs as mod_crm_owner in
-- schema mod_crm. Personal fields are pii_* ciphertext written by the API with the instance's staff keys; bi_* are
-- blind indexes. The database never sees them in clear. Staff reach rows through api_rt and the permissions of the
-- module manifest; the data-subject hook runs as worker_c2. Nothing is granted to worker_c1.

-- ---------------------------------------------------------------- contact
create table mod_crm.contact (
  id                uuid        not null default gen_random_uuid() primary key,
  pii_name          bytea,
  pii_email         bytea,
  pii_phone         bytea,
  bi_email          bytea       unique,
  bi_phone          bytea       unique,
  municipality_ibge char(7)     references core.municipality(ibge_code) on delete restrict,
  legal_basis       text        not null check (legal_basis in ('consent','public_task','legal_obligation')),
  purpose           text[]      not null default '{}',
  status            text        not null default 'active' check (status in ('active','erased')),
  erased_at         timestamptz,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  constraint contact_active_named check (status <> 'active' or pii_name is not null),
  constraint contact_erased_empty check (status <> 'erased' or (pii_name is null and pii_email is null and pii_phone is null
                                         and bi_email is null and bi_phone is null and erased_at is not null))
);
comment on table mod_crm.contact is 'class=C2';
comment on column mod_crm.contact.id is 'class=C1';
comment on column mod_crm.contact.pii_name is 'class=C2';
comment on column mod_crm.contact.pii_email is 'class=C2';
comment on column mod_crm.contact.pii_phone is 'class=C2';
comment on column mod_crm.contact.bi_email is 'class=C2';
comment on column mod_crm.contact.bi_phone is 'class=C2';
comment on column mod_crm.contact.municipality_ibge is 'class=C1';
comment on column mod_crm.contact.legal_basis is 'class=C1';
comment on column mod_crm.contact.purpose is 'class=C1';
comment on column mod_crm.contact.status is 'class=C1';
comment on column mod_crm.contact.erased_at is 'class=C1';
comment on column mod_crm.contact.created_at is 'class=C1';
comment on column mod_crm.contact.updated_at is 'class=C1';

-- ---------------------------------------------------------------- organization
create table mod_crm.organization (
  id                uuid        not null default gen_random_uuid() primary key,
  name              text        not null,
  kind              text        not null default 'other' check (kind in ('public_body','association','company','other')),
  municipality_ibge char(7)     references core.municipality(ibge_code) on delete restrict,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);
comment on table mod_crm.organization is 'class=C1';
comment on column mod_crm.organization.id is 'class=C1';
comment on column mod_crm.organization.name is 'class=C1';
comment on column mod_crm.organization.kind is 'class=C1';
comment on column mod_crm.organization.municipality_ibge is 'class=C1';
comment on column mod_crm.organization.created_at is 'class=C1';
comment on column mod_crm.organization.updated_at is 'class=C1';

create table mod_crm.contact_organization (
  id              uuid        not null default gen_random_uuid() primary key,
  contact_id      uuid        not null references mod_crm.contact(id) on delete cascade,
  organization_id uuid        not null references mod_crm.organization(id) on delete restrict,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  unique (contact_id, organization_id)
);
-- A link can reveal a union, religious or political affiliation, so the table is C2 and the audit trail keys it by
-- its own id, not by the pair of ids.
comment on table mod_crm.contact_organization is 'class=C2';
comment on column mod_crm.contact_organization.id is 'class=C1';
comment on column mod_crm.contact_organization.contact_id is 'class=C1';
comment on column mod_crm.contact_organization.organization_id is 'class=C1';
comment on column mod_crm.contact_organization.created_at is 'class=C1';
comment on column mod_crm.contact_organization.updated_at is 'class=C1';

-- ---------------------------------------------------------------- consent
create table mod_crm.consent_record (
  id           uuid        not null default gen_random_uuid() primary key,
  contact_id   uuid        not null references mod_crm.contact(id) on delete cascade,
  purpose      text        not null,
  channel      text        not null check (channel in ('in_person','phone','email','web','message','other')),
  given_at     timestamptz not null default now(),
  withdrawn_at timestamptz check (withdrawn_at is null or withdrawn_at >= given_at),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
comment on table mod_crm.consent_record is 'class=C1';
comment on column mod_crm.consent_record.id is 'class=C1';
comment on column mod_crm.consent_record.contact_id is 'class=C1';
comment on column mod_crm.consent_record.purpose is 'class=C1';
comment on column mod_crm.consent_record.channel is 'class=C1';
comment on column mod_crm.consent_record.given_at is 'class=C1';
comment on column mod_crm.consent_record.withdrawn_at is 'class=C1';
comment on column mod_crm.consent_record.created_at is 'class=C1';
comment on column mod_crm.consent_record.updated_at is 'class=C1';

-- ---------------------------------------------------------------- interaction (append-only)
create table mod_crm.interaction (
  id          uuid        not null default gen_random_uuid() primary key,
  contact_id  uuid        not null references mod_crm.contact(id) on delete cascade,
  channel     text        not null check (channel in ('in_person','phone','email','web','message','other')),
  occurred_at timestamptz not null,
  pii_summary bytea,
  author_id   uuid        not null references core.app_user(id) on delete restrict,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
comment on table mod_crm.interaction is 'class=C2';
comment on column mod_crm.interaction.id is 'class=C1';
comment on column mod_crm.interaction.contact_id is 'class=C1';
comment on column mod_crm.interaction.channel is 'class=C1';
comment on column mod_crm.interaction.occurred_at is 'class=C1';
comment on column mod_crm.interaction.pii_summary is 'class=C2';
comment on column mod_crm.interaction.author_id is 'class=C1';
comment on column mod_crm.interaction.created_at is 'class=C1';
comment on column mod_crm.interaction.updated_at is 'class=C1';

-- ---------------------------------------------------------------- request and its events
create table mod_crm.request (
  id          uuid        not null default gen_random_uuid() primary key,
  contact_id  uuid        references mod_crm.contact(id) on delete set null,
  category    text        not null,
  status      text        not null default 'open' check (status in ('open','forwarded','answered','closed')),
  due_on      date,
  assignee_id uuid        references core.app_user(id) on delete restrict,
  pii_detail  bytea,
  opened_at   timestamptz not null default now(),
  closed_at   timestamptz,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  constraint request_closed_dated check ((status = 'closed') = (closed_at is not null))
);
comment on table mod_crm.request is 'class=C2';
comment on column mod_crm.request.id is 'class=C1';
comment on column mod_crm.request.contact_id is 'class=C1';
comment on column mod_crm.request.category is 'class=C1';
comment on column mod_crm.request.status is 'class=C1';
comment on column mod_crm.request.due_on is 'class=C1';
comment on column mod_crm.request.assignee_id is 'class=C1';
comment on column mod_crm.request.pii_detail is 'class=C2';
comment on column mod_crm.request.opened_at is 'class=C1';
comment on column mod_crm.request.closed_at is 'class=C1';
comment on column mod_crm.request.created_at is 'class=C1';
comment on column mod_crm.request.updated_at is 'class=C1';

create table mod_crm.request_event (
  id          uuid        not null default gen_random_uuid() primary key,
  request_id  uuid        not null references mod_crm.request(id) on delete cascade,
  kind        text        not null check (kind in ('status','note','forward','assign')),
  from_status text,
  to_status   text,
  pii_note    bytea,
  actor_id    uuid        not null references core.app_user(id) on delete restrict,
  at          timestamptz not null default now(),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
comment on table mod_crm.request_event is 'class=C2';
comment on column mod_crm.request_event.id is 'class=C1';
comment on column mod_crm.request_event.request_id is 'class=C1';
comment on column mod_crm.request_event.kind is 'class=C1';
comment on column mod_crm.request_event.from_status is 'class=C1';
comment on column mod_crm.request_event.to_status is 'class=C1';
comment on column mod_crm.request_event.pii_note is 'class=C2';
comment on column mod_crm.request_event.actor_id is 'class=C1';
comment on column mod_crm.request_event.at is 'class=C1';
comment on column mod_crm.request_event.created_at is 'class=C1';
comment on column mod_crm.request_event.updated_at is 'class=C1';

-- ---------------------------------------------------------------- guards
-- Any change to who a request is assigned to, clearing it included, needs tekne.crm.request.assign, not only
-- request.edit. Invoker rights:
-- the check runs as the caller, every name is schema-qualified.
create function mod_crm.request_assign_guard() returns trigger language plpgsql as $$
begin
  if new.assignee_id is distinct from (case when tg_op = 'UPDATE' then old.assignee_id end)
     and current_user = 'api_rt'
     and not core.has_permission('tekne.crm.request.assign') then
    raise exception 'tekne.crm: assigning a request needs tekne.crm.request.assign';
  end if;
  return new;
end $$;
create trigger assign_guard before insert or update of assignee_id on mod_crm.request
  for each row execute function mod_crm.request_assign_guard();

-- True when the contact exists and is not erased. Invoker rights: the caller's own read policy applies, so a caller
-- who cannot read the contact cannot link to it either.
create function mod_crm.contact_is_active(p_contact uuid) returns boolean language sql stable as $$
  select exists (select 1 from mod_crm.contact c where c.id = p_contact and c.status = 'active')
$$;

-- ---------------------------------------------------------------- row level security
alter table mod_crm.contact enable row level security;              alter table mod_crm.contact force row level security;
alter table mod_crm.organization enable row level security;         alter table mod_crm.organization force row level security;
alter table mod_crm.contact_organization enable row level security; alter table mod_crm.contact_organization force row level security;
alter table mod_crm.consent_record enable row level security;       alter table mod_crm.consent_record force row level security;
alter table mod_crm.interaction enable row level security;          alter table mod_crm.interaction force row level security;
alter table mod_crm.request enable row level security;              alter table mod_crm.request force row level security;
alter table mod_crm.request_event enable row level security;        alter table mod_crm.request_event force row level security;

-- staff, through the API (aal2 is required inside core.has_permission)
create policy staff_read on mod_crm.contact for select to api_rt using (core.has_permission('tekne.crm.contact.read'));
create policy staff_insert on mod_crm.contact for insert to api_rt with check (core.has_permission('tekne.crm.contact.edit') and status = 'active');
create policy staff_update on mod_crm.contact for update to api_rt
  using (core.has_permission('tekne.crm.contact.edit') and status = 'active') with check (status = 'active');

create policy staff_read on mod_crm.organization for select to api_rt using (core.has_permission('tekne.crm.contact.read'));
create policy staff_insert on mod_crm.organization for insert to api_rt with check (core.has_permission('tekne.crm.contact.edit'));
create policy staff_update on mod_crm.organization for update to api_rt
  using (core.has_permission('tekne.crm.contact.edit')) with check (core.has_permission('tekne.crm.contact.edit'));

create policy staff_read on mod_crm.contact_organization for select to api_rt using (core.has_permission('tekne.crm.contact.read'));
create policy staff_insert on mod_crm.contact_organization for insert to api_rt
  with check (core.has_permission('tekne.crm.contact.edit') and mod_crm.contact_is_active(contact_id));
create policy staff_delete on mod_crm.contact_organization for delete to api_rt using (core.has_permission('tekne.crm.contact.edit'));

create policy staff_read on mod_crm.consent_record for select to api_rt using (core.has_permission('tekne.crm.contact.read'));
create policy staff_insert on mod_crm.consent_record for insert to api_rt
  with check (core.has_permission('tekne.crm.contact.edit') and withdrawn_at is null and mod_crm.contact_is_active(contact_id));
create policy staff_withdraw on mod_crm.consent_record for update to api_rt
  using (core.has_permission('tekne.crm.contact.edit') and withdrawn_at is null) with check (withdrawn_at is not null and withdrawn_at <= now());

create policy staff_read on mod_crm.interaction for select to api_rt using (core.has_permission('tekne.crm.contact.read'));
create policy staff_insert on mod_crm.interaction for insert to api_rt
  with check (core.has_permission('tekne.crm.interaction.write') and author_id = auth.uid() and mod_crm.contact_is_active(contact_id));

create policy staff_read on mod_crm.request for select to api_rt using (core.has_permission('tekne.crm.contact.read'));
create policy staff_insert on mod_crm.request for insert to api_rt
  with check (core.has_permission('tekne.crm.request.edit') and (contact_id is null or mod_crm.contact_is_active(contact_id)));
create policy staff_update on mod_crm.request for update to api_rt
  using (core.has_permission('tekne.crm.request.edit'))
  with check (core.has_permission('tekne.crm.request.edit') and (pii_detail is null or contact_id is null or mod_crm.contact_is_active(contact_id)));

create policy staff_read on mod_crm.request_event for select to api_rt using (core.has_permission('tekne.crm.contact.read'));
create policy staff_insert on mod_crm.request_event for insert to api_rt
  with check (core.has_permission('tekne.crm.request.edit') and actor_id = auth.uid()
              and (pii_note is null or not exists (select 1 from mod_crm.request r where r.id = request_id
                                                     and r.contact_id is not null and not mod_crm.contact_is_active(r.contact_id))));

-- data-subject hook (export and erase), C2 pool only
-- The hook reads, and every write it can make leaves the erased end state: no personal field and no blind index.
-- It cannot write personal data back or reactivate a contact. Which subject a lease covers is not bound here
-- (design 0006 §5, residual).
create policy subject_read on mod_crm.contact for select to worker_c2 using (true);
create policy subject_erase on mod_crm.contact for update to worker_c2 using (true) with check (status = 'erased');
create policy subject_read on mod_crm.consent_record for select to worker_c2 using (true);
create policy subject_read on mod_crm.organization for select to worker_c2 using (true);
create policy subject_read on mod_crm.contact_organization for select to worker_c2 using (true);
create policy subject_erase on mod_crm.contact_organization for delete to worker_c2 using (true);
create policy subject_read on mod_crm.interaction for select to worker_c2 using (true);
create policy subject_erase on mod_crm.interaction for update to worker_c2 using (true) with check (pii_summary is null);
create policy subject_read on mod_crm.request for select to worker_c2 using (true);
create policy subject_erase on mod_crm.request for update to worker_c2 using (true) with check (pii_detail is null);
create policy subject_read on mod_crm.request_event for select to worker_c2 using (true);
create policy subject_erase on mod_crm.request_event for update to worker_c2 using (true) with check (pii_note is null);

-- ---------------------------------------------------------------- grants (no delete for staff except links)
grant usage on schema mod_crm to api_rt, worker_c2;
grant select, insert on mod_crm.contact, mod_crm.organization, mod_crm.consent_record, mod_crm.interaction,
  mod_crm.request, mod_crm.request_event, mod_crm.contact_organization to api_rt;
grant update (pii_name, pii_email, pii_phone, bi_email, bi_phone, municipality_ibge, legal_basis, purpose, updated_at)
  on mod_crm.contact to api_rt;
grant update (name, kind, municipality_ibge, updated_at) on mod_crm.organization to api_rt;
grant update (withdrawn_at, updated_at) on mod_crm.consent_record to api_rt;
grant update (category, status, due_on, assignee_id, pii_detail, closed_at, updated_at) on mod_crm.request to api_rt;
grant delete on mod_crm.contact_organization to api_rt;

grant select on mod_crm.contact, mod_crm.organization, mod_crm.consent_record, mod_crm.contact_organization,
  mod_crm.interaction, mod_crm.request, mod_crm.request_event to worker_c2;
grant update (pii_name, pii_email, pii_phone, bi_email, bi_phone, status, erased_at, updated_at) on mod_crm.contact to worker_c2;
grant update (pii_summary, updated_at) on mod_crm.interaction to worker_c2;
grant update (pii_detail, updated_at) on mod_crm.request to worker_c2;
grant update (pii_note, updated_at) on mod_crm.request_event to worker_c2;
grant delete on mod_crm.contact_organization to worker_c2;

-- ---------------------------------------------------------------- audit
create trigger audit after insert or update or delete on mod_crm.contact for each row execute function audit.row_trigger();
create trigger audit after insert or update or delete on mod_crm.organization for each row execute function audit.row_trigger();
create trigger audit after insert or update or delete on mod_crm.contact_organization for each row execute function audit.row_trigger();
create trigger audit after insert or update or delete on mod_crm.consent_record for each row execute function audit.row_trigger();
create trigger audit after insert or update or delete on mod_crm.interaction for each row execute function audit.row_trigger();
create trigger audit after insert or update or delete on mod_crm.request for each row execute function audit.row_trigger();
create trigger audit after insert or update or delete on mod_crm.request_event for each row execute function audit.row_trigger();
