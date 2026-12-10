# Sourced by run.sh after the core checks: the tekne.crm module of the demo tenant (design 0006). Synthetic data only.
# Uses the helpers and users of run.sh. NEWU is given the module's attendant role here.
echo "# module tekne.crm (design 0006): manifest sync, staff access, guards, data-subject erase"
CT=00000000-0000-7000-8000-00000000c701; RQ=00000000-0000-7000-8000-00000000c702; CS=00000000-0000-7000-8000-00000000c703
sup "set session_replication_role = replica; insert into core.role_assignment (id, user_id, role_id, granted_by) values ('00000000-0000-7000-8000-0000000000a6', '$NEWU', 'tekne.crm.attendant', '$CHIEF')" >/dev/null

equals "bootstrap registers the module enabled" "tekne.crm|crm|true" sup "select module_id||'|'||short||'|'||enabled from core.module_registry where module_id = 'tekne.crm'"
equals "bootstrap syncs the manifest roles and permissions" "3|9|24" sup "select (select count(*) from core.role where module_id = 'tekne.crm'), (select count(*) from core.permission where module_id = 'tekne.crm'), (select count(*) from core.role_permission rp join core.permission p on p.id = rp.permission_id where p.module_id = 'tekne.crm')"
sup "set session_replication_role = replica; insert into core.role_permission (role_id, permission_id) values ('comunicacao', 'tekne.crm.contact.read')" >/dev/null
node "$ROOT/packages/core-config/bin/mandato.js" bootstrap "$ROOT/tenants/demo" "$DB" >/dev/null
equals "a grant the manifest does not list is removed on the next bootstrap" 0 sup "select count(*) from core.role_permission where role_id = 'comunicacao' and permission_id = 'tekne.crm.contact.read'"
equals "the migration lint still refuses other core objects" "object outside the module schema" node -e "import('$ROOT/packages/db/src/migrate.js').then(m => console.log(m.forbiddenStatements('select * from core.app_user').join()))"
equals "the migration lint accepts the staff check and the caller id" "" node -e "import('$ROOT/packages/db/src/migrate.js').then(m => console.log(m.forbiddenStatements(\"create policy p on t for insert to api_rt with check (core.has_permission('x') and author_id = auth.uid())\").join()))"
equals "the migration lint refuses the other core checks" "object outside the module schema" node -e "import('$ROOT/packages/db/src/migrate.js').then(m => console.log(m.forbiddenStatements(\"create policy p on t for select to api_rt using (core.is_staff() and core.recent_totp('5 minutes'))\").join()))"
equals "a manifest cannot grant a permission outside its module" "permission core.staff.manage is outside vendor.x" node -e "import('$ROOT/packages/db/src/migrate.js').then(m => console.log(m.manifestProblems({ id: 'vendor.x', permissions: [{ id: 'core.staff.manage', roles: ['chefe_gabinete'] }] }).join()))"
NOCRM=$(mktemp -d); cp -r "$ROOT/tenants/demo/." "$NOCRM"; sed -i '/id: tekne.crm/d' "$NOCRM/tenant.yaml"
node "$ROOT/packages/core-config/bin/mandato.js" bootstrap "$NOCRM" "$DB" >/dev/null
equals "a module left out of tenant.yaml keeps no grant on core roles" "f|0" sup "select (select enabled from core.module_registry where module_id = 'tekne.crm'), (select count(*) from core.role_permission rp join core.permission p on p.id = rp.permission_id where p.module_id = 'tekne.crm')"
equals "and the chief of staff then reads no contact" 0 as api_rt "$(claims $CHIEF aal2)" "select count(*) from mod_crm.contact"
node "$ROOT/packages/core-config/bin/mandato.js" bootstrap "$ROOT/tenants/demo" "$DB" >/dev/null; rm -rf "$NOCRM"
equals "putting it back restores its grants" "t|24" sup "select (select enabled from core.module_registry where module_id = 'tekne.crm'), (select count(*) from core.role_permission rp join core.permission p on p.id = rp.permission_id where p.module_id = 'tekne.crm')"

NEWCONTACT="insert into mod_crm.contact (id, pii_name, pii_email, bi_email, legal_basis, purpose) values ('$CT', '\\x01', '\\x02', '\\x03', 'public_task', '{atendimento}')"
fails "a role without CRM permissions cannot add a contact" as api_rt "$(claims $COMM aal2)" "$NEWCONTACT"
fails "the attendant without aal2 cannot add a contact" as api_rt "$(claims $NEWU aal1)" "$NEWCONTACT"
ok "the attendant adds a contact" as api_rt "$(claims $NEWU aal2)" "$NEWCONTACT"
equals "a role without CRM permissions sees no contact" 0 as api_rt "$(claims $COMM aal2)" "select count(*) from mod_crm.contact"
equals "the parliamentarian reads contacts" 1 as api_rt "$(claims $PARL aal2)" "select count(*) from mod_crm.contact"
fails "the parliamentarian cannot edit contacts" as api_rt "$(claims $PARL aal2)" "insert into mod_crm.contact (legal_basis, pii_name) values ('consent', '\\x01')"
fails "staff cannot delete a contact" as api_rt "$(claims $CHIEF aal2)" "delete from mod_crm.contact where id = '$CT'"
fails "staff cannot set a contact as erased" as api_rt "$(claims $CHIEF aal2)" "update mod_crm.contact set status = 'erased' where id = '$CT'"
fails "worker_c1 cannot read contacts" as worker_c1 '{}' "select count(*) from mod_crm.contact"
sup "set session_replication_role = replica; update core.module_registry set enabled = false where module_id = 'tekne.crm'" >/dev/null
equals "a disabled module grants nothing" 0 as api_rt "$(claims $NEWU aal2)" "select count(*) from mod_crm.contact"
sup "set session_replication_role = replica; update core.module_registry set enabled = true where module_id = 'tekne.crm'" >/dev/null

fails "an interaction cannot name another author" as api_rt "$(claims $NEWU aal2)" "insert into mod_crm.interaction (contact_id, channel, occurred_at, pii_summary, author_id) values ('$CT', 'phone', now(), '\\x04', '$PARL')"
ok "the attendant records an interaction" as api_rt "$(claims $NEWU aal2)" "insert into mod_crm.interaction (contact_id, channel, occurred_at, pii_summary, author_id) values ('$CT', 'phone', now(), '\\x04', '$NEWU')"
fails "interactions are append-only" as api_rt "$(claims $CHIEF aal2)" "update mod_crm.interaction set channel = 'email'"
ok "the attendant opens a request" as api_rt "$(claims $NEWU aal2)" "insert into mod_crm.request (id, contact_id, category, pii_detail) values ('$RQ', '$CT', 'saude', '\\x05')"
fails "the attendant cannot assign a request" as api_rt "$(claims $NEWU aal2)" "update mod_crm.request set assignee_id = '$NEWU' where id = '$RQ'"
fails "nor open one already assigned" as api_rt "$(claims $NEWU aal2)" "insert into mod_crm.request (category, assignee_id) values ('saude', '$NEWU')"
ok "the chief of staff assigns it" as api_rt "$(claims $CHIEF aal2)" "update mod_crm.request set assignee_id = '$NEWU' where id = '$RQ'"
fails "the attendant cannot clear the assignee" as api_rt "$(claims $NEWU aal2)" "update mod_crm.request set assignee_id = null where id = '$RQ'"
fails "a closed request needs its closing date" as api_rt "$(claims $NEWU aal2)" "update mod_crm.request set status = 'closed' where id = '$RQ'"
fails "an event cannot name another actor" as api_rt "$(claims $NEWU aal2)" "insert into mod_crm.request_event (request_id, kind, pii_note, actor_id) values ('$RQ', 'note', '\\x06', '$CHIEF')"
ok "the attendant notes an event" as api_rt "$(claims $NEWU aal2)" "insert into mod_crm.request_event (request_id, kind, pii_note, actor_id) values ('$RQ', 'note', '\\x06', '$NEWU')"
ok "the attendant records a consent" as api_rt "$(claims $NEWU aal2)" "insert into mod_crm.consent_record (id, contact_id, purpose, channel) values ('$CS', '$CT', 'boletim', 'in_person')"
ok "the consent is withdrawn" as api_rt "$(claims $NEWU aal2)" "update mod_crm.consent_record set withdrawn_at = now() where id = '$CS'"
fails "a withdrawal cannot be dated in the future" as api_rt "$(claims $NEWU aal2)" "insert into mod_crm.consent_record (id, contact_id, purpose, channel) values ('00000000-0000-7000-8000-00000000c704', '$CT', 'agenda', 'web'); update mod_crm.consent_record set withdrawn_at = now() + interval '1 day' where id = '00000000-0000-7000-8000-00000000c704'"
OG=00000000-0000-7000-8000-00000000c705
ok "the attendant links the contact to an organization" as api_rt "$(claims $NEWU aal2)" "insert into mod_crm.organization (id, name, kind) values ('$OG', 'Associacao Exemplo', 'association'); insert into mod_crm.contact_organization (contact_id, organization_id) values ('$CT', '$OG')"
equals "a link is audited by its own id, not by the pair" 0 sup "select count(*) from audit.event where entity = 'mod_crm.contact_organization' and entity_id like '%|%'"
equals "a withdrawn consent cannot be given back" 0 as api_rt "$(claims $NEWU aal2)" "with u as (update mod_crm.consent_record set withdrawn_at = null where id = '$CS' returning 1) select count(*) from u"
equals "staff writes to the CRM are audited" 1 sup "select (count(*) > 0)::int from audit.event where entity like 'mod_crm.%'"

# The hook's own SQL, read from worker/crm, so the test cannot drift from what the module runs.
HOOK="$ROOT/tenants/demo/modules/crm/worker"
hook_sql() { python3 -I -c 'import sys, importlib.util as u
s = u.spec_from_file_location("crm", sys.argv[1] + "/crm/__init__.py"); m = u.module_from_spec(s); s.loader.exec_module(m)
q = m.ERASE_SQL if sys.argv[2] == "erase" else list(m.EXPORT_SQL.values()) if sys.argv[2] == "export" else [m.EXPORT_SQL[sys.argv[2]]]
print(";\n".join(x.replace(":id", "%r" % sys.argv[3]) for x in q))' "$HOOK" "$1" "$2"; }
EXPORT_TABLES=$(python3 -I -c 'import sys, re, importlib.util as u
s = u.spec_from_file_location("crm", sys.argv[1] + "/crm/__init__.py"); m = u.module_from_spec(s); s.loader.exec_module(m)
print(" ".join(sorted({t for q in m.EXPORT_SQL.values() for t in re.findall(r"mod_crm\.(\w+)", q)})))' "$HOOK")
equals "export reads every table that holds something about the contact" "$EXPORT_TABLES" sup "select string_agg(table_name, ' ' order by table_name) from information_schema.tables where table_schema = 'mod_crm'"
equals "export returns the request notes and the organization links" "1|1" as worker_c2 '{}' "select (select count(*) from ($(hook_sql request_events $CT)) x), (select count(*) from ($(hook_sql organizations $CT)) y)"
ERASE=$(hook_sql erase $CT)
JE=00000000-0000-7000-8000-00000000c7e1
sup "set session_replication_role = replica; insert into core.job (id, queue, data_class, payload) values ('$JE', 'crm.subject_erase', 'C2', '{}')" >/dev/null
TE=$($PSQL -U worker_c2 -d "$DB" -c "select lease_token from core.claim_job(array['crm.subject_erase'],'w2')" | tail -1)
fails "the hook cannot erase without a job lease (no audit actor)" as worker_c2 '{}' "$ERASE"
fails "the hook cannot leave personal data on an erased contact" as worker_c2 '{}' "select audit.bind_lease('$TE'); update mod_crm.contact set status = 'erased', erased_at = now() where id = '$CT'"
ok "the data-subject hook erases a contact under its C2 job lease" as worker_c2 '{}' "select audit.bind_lease('$TE'); $ERASE"
equals "no personal field is left and the C1 skeleton stays" "erased|0|0|0|1|1" sup "select (select status from mod_crm.contact where id = '$CT'), (select count(*) from mod_crm.interaction where pii_summary is not null), (select count(*) from mod_crm.request where pii_detail is not null), (select count(*) from mod_crm.request_event where pii_note is not null), (select count(*) from mod_crm.interaction), (select count(*) from mod_crm.request)"
equals "staff cannot edit an erased contact" 0 as api_rt "$(claims $CHIEF aal2)" "with u as (update mod_crm.contact set pii_name = '\\x09' where id = '$CT' returning 1) select count(*) from u"
fails "staff cannot add an interaction to an erased contact" as api_rt "$(claims $NEWU aal2)" "insert into mod_crm.interaction (contact_id, channel, occurred_at, pii_summary, author_id) values ('$CT', 'phone', now(), '\\x07', '$NEWU')"
fails "nor open a request for it" as api_rt "$(claims $NEWU aal2)" "insert into mod_crm.request (contact_id, category) values ('$CT', 'saude')"
fails "nor put a detail back on its request" as api_rt "$(claims $CHIEF aal2)" "update mod_crm.request set pii_detail = '\\x08' where id = '$RQ'"
fails "nor add a note to its request" as api_rt "$(claims $NEWU aal2)" "insert into mod_crm.request_event (request_id, kind, pii_note, actor_id) values ('$RQ', 'note', '\\x08', '$NEWU')"
fails "nor link it to an organization" as api_rt "$(claims $NEWU aal2)" "insert into mod_crm.contact_organization (contact_id, organization_id) values ('$CT', '$OG')"
fails "nor record a consent for it" as api_rt "$(claims $NEWU aal2)" "insert into mod_crm.consent_record (contact_id, purpose, channel) values ('$CT', 'boletim', 'web')"
ok "the request of an erased contact can still be closed" as api_rt "$(claims $CHIEF aal2)" "update mod_crm.request set status = 'closed', closed_at = now() where id = '$RQ'"
fails "the hook cannot write personal data back" as worker_c2 '{}' "select audit.bind_lease('$TE'); update mod_crm.interaction set pii_summary = '\\x0a' where contact_id = '$CT'"
fails "the hook cannot reactivate an erased contact" as worker_c2 '{}' "select audit.bind_lease('$TE'); update mod_crm.contact set status = 'active', pii_name = '\\x0b', erased_at = null where id = '$CT'"
fails "worker_c2 cannot add contacts outside erase" as worker_c2 '{}' "insert into mod_crm.contact (legal_basis, pii_name) values ('consent', '\\x01')"
