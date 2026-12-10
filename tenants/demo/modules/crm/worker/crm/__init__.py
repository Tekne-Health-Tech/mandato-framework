"""tekne.crm worker: the data-subject hook (design 0006 §5). No jobs, no AI, no connectors.

export() returns what the module holds about one contact, with personal fields still as ciphertext: the API decrypts
them for the requester with the staff keys. erase() removes every personal field and keeps the C1 skeleton (ids,
dates, categories), so counts stay true and nothing about the person remains. Both run in the C2 pool.
"""
from typing import Any

ERASE_SQL = [
    "update mod_crm.interaction set pii_summary = null, updated_at = now() where contact_id = :id",
    "update mod_crm.request_event set pii_note = null, updated_at = now()"
    " where request_id in (select id from mod_crm.request where contact_id = :id)",
    "update mod_crm.request set pii_detail = null, updated_at = now() where contact_id = :id",
    "delete from mod_crm.contact_organization where contact_id = :id",
    "update mod_crm.contact set pii_name = null, pii_email = null, pii_phone = null, bi_email = null, bi_phone = null,"
    " status = 'erased', erased_at = now(), updated_at = now() where id = :id",
]

EXPORT_SQL = {
    "contact": "select id, pii_name, pii_email, pii_phone, municipality_ibge, legal_basis, purpose, status, created_at"
               " from mod_crm.contact where id = :id",
    "consent": "select purpose, channel, given_at, withdrawn_at from mod_crm.consent_record where contact_id = :id",
    "interactions": "select channel, occurred_at, pii_summary from mod_crm.interaction where contact_id = :id",
    "requests": "select id, category, status, opened_at, closed_at, pii_detail from mod_crm.request where contact_id = :id",
    "request_events": "select e.request_id, e.kind, e.from_status, e.to_status, e.at, e.pii_note from mod_crm.request_event e"
                      " join mod_crm.request r on r.id = e.request_id where r.contact_id = :id",
    "organizations": "select o.name, o.kind, l.created_at from mod_crm.contact_organization l"
                     " join mod_crm.organization o on o.id = l.organization_id where l.contact_id = :id",
}


# Both hooks take the runtime's database handle as a second argument; the frozen contract in design 0001 §7.1 names
# only subject_ref (design 0006 §5). subject_ref is one contact id. Callers run them inside ctx.tx(), under the
# job's C2 lease, so every write is audited with the job as actor.


def export(subject_ref: str, db: Any) -> dict[str, list]:
    return {name: db.run(sql, id=subject_ref) for name, sql in EXPORT_SQL.items()}


def erase(subject_ref: str, db: Any) -> None:
    for sql in ERASE_SQL:
        db.run(sql, id=subject_ref)


jobs: list[Any] = []
connectors: list[Any] = []
providers: list[Any] = []
