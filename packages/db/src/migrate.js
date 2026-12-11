// `mandato bootstrap` and `mandato migrate` (backlog E0.4, design 0001 §7.2). Shells out to psql; connection comes
// from the standard PG* environment variables, and the database name from the first argument.
//   bootstrap: as a superuser, once per instance, on every framework upgrade and whenever a module is added: applies
//              0001 if absent and every later core migration not yet recorded (each in one transaction that also
//              records it), creates each module's NOLOGIN owner role and schema, lets migrator SET ROLE to it.
//   migrate:   as `migrator`, forward-only: records 0001 (applied before the log existed), refuses a core migration
//              that bootstrap has not applied, then applies module migrations in order, each in one
//              transaction under a migration lease and SET ROLE mod_<short>_owner. A recorded file whose hash
//              changed aborts. Forbidden statements are rejected before anything runs.
import { createHash, randomBytes } from 'node:crypto';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { join, resolve, dirname } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { FRAMEWORK_VERSION, inside, loadTenant } from '../../core-config/src/load.js';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../../..');
const CORE_DIR = join(root, 'packages/db/migrations');
const coreFiles = () => readdirSync(CORE_DIR).filter((f) => /^\d{4}_core\.sql$/.test(f)).sort();
const sha = (text) => createHash('sha256').update(text, 'utf8').digest('hex');
const lit = (s) => `'${String(s).replace(/'/g, "''")}'`;

function psql(db, user, sql, { file } = {}) {
  const args = ['-X', '-q', '-At', '-v', 'ON_ERROR_STOP=1', '-d', db, '-U', user];
  const r = spawnSync('psql', file ? [...args, '-f', file] : [...args, '-f', '-'], { input: file ? undefined : sql, encoding: 'utf8' });
  if (r.status !== 0) throw new Error((r.stderr || r.stdout).trim());
  return r.stdout.trim();
}

// §7.2: a module migration may not create SECURITY DEFINER functions, event triggers, extensions or roles, and may
// not change roles, grants on other schemas or session authorization. Comments and string bodies are stripped first.
// This screen is an early lint. The boundary is the database: migrator is a member of no core or audit owner role,
// record_migration needs the transaction's own migration lease, and the file runs through EXECUTE, so psql never
// interprets it (no backslash commands such as \i or \!).
const FORBIDDEN = [
  [/\bsecurity\s+definer\b/i, 'SECURITY DEFINER'], [/\bevent\s+trigger\b/i, 'event trigger'],
  [/\bcreate\s+(or\s+replace\s+)?extension\b/i, 'CREATE EXTENSION'], [/\b(create|alter|drop)\s+(role|user|group)\b/i, 'role DDL'],
  [/\bset\s+(session\s+)?role\b/i, 'SET ROLE'], [/\bset\s+session\s+authorization\b/i, 'SET SESSION AUTHORIZATION'],
  [/\bsearch_path\b/i, 'search_path change'], [/\bset_config\b/i, 'set_config'], [/\b(core|audit|api|public|pg_catalog|auth)\s*\./i, 'object outside the module schema'],
  [/\bgrant\b[\s\S]*\bto\s+(public|anon|authenticated)\b/i, 'grant to client roles'], [/\bcopy\b[\s\S]*\b(program|from\s+'\/)/i, 'COPY from server'],
];
export function forbiddenStatements(sql) {
  const code = sql.replace(/--[^\n]*/g, '').replace(/\/\*[\s\S]*?\*\//g, '').replace(/'(?:[^']|'')*'/g, "''")
    .replace(/\breferences\s+core\.\w+\s*\(\s*(id|ibge_code)\s*\)/gi, 'references ok')   // FK to a referenceable core column (§7.2, Appendix A)
    .replace(/\bexecute\s+function\s+audit\.row_trigger\s*\(\s*\)/gi, 'execute ok')   // the audit row trigger (design 0003 §6.4)
    // The staff check and the caller's id a module may use in its policies and trigger functions (design 0006 §3).
    // core.has_permission is SECURITY DEFINER in core and reads only the caller's own claims and role rows, and it
    // honours a disabled module; auth.uid() reads the caller's own claims. The module gains no rights by naming them.
    .replace(/\bcore\.has_permission\s*\(/gi, 'staff_check(')
    .replace(/\bauth\.uid\s*\(\s*\)/gi, 'caller_id()');
  return FORBIDDEN.filter(([re]) => re.test(code)).map(([, why]) => why);
}

function localModules(tenantDir) {
  const { config, errors } = loadTenant(tenantDir);
  if (errors.length) throw new Error(`tenant invalid:\n${errors.join('\n')}`);
  return config.modules.filter((m) => !m.id.startsWith('core.')).map((m) => {
    const dir = join(tenantDir, 'modules', m.id.split('.')[1]);
    const manifest = JSON.parse(readFileSync(join(dir, 'mandato.module.json'), 'utf8'));
    return { id: m.id, short: manifest.short, requires: manifest.requires_modules ?? [], migrations: manifest.migrations ? inside(dir, manifest.migrations) : null };
  });
}

/** Dependency order (requires_modules first); a cycle or an unknown dependency is an error. */
function ordered(mods) {
  const byId = new Map(mods.map((m) => [m.id, m])); const out = []; const state = new Map();
  const visit = (m, path) => {
    if (state.get(m.id) === 'done') return;
    if (state.get(m.id) === 'open') throw new Error(`module dependency cycle: ${[...path, m.id].join(' -> ')}`);
    state.set(m.id, 'open');
    for (const d of m.requires) { if (d.startsWith('core.')) continue; if (!byId.has(d)) throw new Error(`${m.id} requires ${d}, which is not enabled`); visit(byId.get(d), [...path, m.id]); }
    state.set(m.id, 'done'); out.push(m);
  };
  for (const m of [...mods].sort((a, b) => (a.id < b.id ? -1 : 1))) visit(m, []);
  return out;
}

export function bootstrap(db, tenantDir, superuser = process.env.PGUSER || 'postgres') {
  const has = psql(db, superuser, "select count(*) from pg_namespace where nspname = 'core'");
  if (has === '0') psql(db, superuser, null, { file: join(CORE_DIR, '0001_core.sql') });
  const recorded = new Map(psql(db, superuser, "select migration_id || '=' || sha256 from audit.migration_log where module_id = 'core'")
    .split('\n').filter(Boolean).map((l) => l.split('=')));
  for (const f of coreFiles().filter((x) => x !== '0001_core.sql')) {
    const text = readFileSync(join(CORE_DIR, f), 'utf8'); const hash = sha(text);
    if (recorded.has(f)) {
      if (recorded.get(f) !== hash) throw new Error(`core migration ${f} changed after it was applied; migrations are forward-only`);
      continue;
    }
    // Applied and recorded atomically: the superuser runs the file, then acts as migrator to record it under a lease.
    psql(db, superuser, `begin;\n${text}\nset local session authorization migrator;
      select audit.bind_migration('core', ${lit(f)}); select audit.record_migration('core', ${lit(f)}, ${lit(hash)});
      commit;`);
  }
  for (const m of localModules(tenantDir)) {
    const role = `mod_${m.short}_owner`;
    psql(db, superuser, `do $$ begin
        if not exists (select 1 from pg_roles where rolname = ${lit(role)}) then execute format('create role %I', ${lit(role)}); end if;
        execute format('alter role %I nologin noinherit nosuperuser nobypassrls nocreaterole nocreatedb noreplication', ${lit(role)});
      end $$;
      create schema if not exists ${'mod_' + m.short} authorization ${role};
      revoke all on schema ${'mod_' + m.short} from public;
      grant ${role} to migrator;
      grant usage on schema audit to ${role};
      grant execute on function audit.row_trigger() to ${role};   -- module tables carry the audit trigger (design 0003 §6.4)
      grant usage on schema ${'mod_' + m.short} to audit_owner;    -- audit.write resolves the entity name; no table rights
      grant usage on schema core to ${role};                        -- name resolution only: rights below are per column
      ${REFERENCEABLE.map((r) => `grant references (${r.column}) on core.${r.table} to ${role};`).join('\n      ')}`);
  }
  syncModules(db, tenantDir, superuser);
}

// §7.2 and Appendix A: the core columns a module table may reference. Kept short on purpose; add a column here
// only together with its Appendix A `ref` mark.
const REFERENCEABLE = [{ table: 'app_user', column: 'id' }, { table: 'municipality', column: 'ibge_code' }];

/** A manifest may declare roles and permissions only under its own module id (design 0006 §3): otherwise a module
 * could grant itself a core permission that the migration lint keeps it from touching. Returns the problems found. */
export function manifestProblems(m) {
  const own = (x) => typeof x === 'string' && x.startsWith(`${m.id}.`);
  return [
    ...(m.roles ?? []).filter((r) => !own(r.id)).map((r) => `role ${r.id} is outside ${m.id}`),
    ...(m.permissions ?? []).filter((p) => !own(p.id)).map((p) => `permission ${p.id} is outside ${m.id}`),
  ];
}

// §7.2 boot step "sync role and permission rows from manifests" (design 0006 §3): every enabled module gets its
// module_registry row, its roles and permissions, and exactly the grants its manifest lists. A grant the manifest no
// longer lists is removed, so narrowing a manifest narrows access. A module left out of tenant.yaml is disabled:
// core.has_role then ignores its roles, and its grants to core roles are removed. Seed-style write: one transaction,
// triggers off, as superuser.
function syncModules(db, tenantDir, superuser) {
  const mods = manifests(tenantDir);
  const bad = mods.flatMap((m) => manifestProblems(m).map((why) => `${m.id}: ${why}`));
  if (bad.length) throw new Error(`manifest rejected:\n${bad.join('\n')}`);
  const stmts = ['begin;', 'set local session_replication_role = replica;'];
  for (const m of mods) {
    stmts.push(`insert into core.module_registry (module_id, short, version, enabled) values (${lit(m.id)}, ${lit(m.short)}, ${lit(m.version)}, true)
      on conflict (module_id) do update set short = excluded.short, version = excluded.version, enabled = true, updated_at = now();`);
    for (const r of m.roles ?? []) stmts.push(`insert into core.role (id, label, module_id) values (${lit(r.id)}, ${lit(r.label)}, ${lit(m.id)})
      on conflict (id) do update set label = excluded.label, updated_at = now() where core.role.module_id = ${lit(m.id)};`);
    for (const p of m.permissions ?? []) stmts.push(`insert into core.permission (id, label, module_id) values (${lit(p.id)}, ${lit(p.id)}, ${lit(m.id)})
      on conflict (id) do nothing;`);
    const pairs = (m.permissions ?? []).flatMap((p) => p.roles.map((r) => `(${lit(r)}, ${lit(p.id)})`));
    stmts.push(`delete from core.role_permission rp using core.permission p where p.id = rp.permission_id and p.module_id = ${lit(m.id)}
      ${pairs.length ? `and (rp.role_id, rp.permission_id) not in (${pairs.join(', ')})` : ''};`);
    if (pairs.length) stmts.push(`insert into core.role_permission (role_id, permission_id) values ${pairs.join(', ')} on conflict do nothing;`);
  }
  const ids = mods.map((m) => lit(m.id));
  stmts.push(`update core.module_registry set enabled = false, updated_at = now() where enabled${ids.length ? ` and module_id not in (${ids.join(', ')})` : ''};`);
  // A disabled module keeps no grant on any role: core roles would otherwise still hold its permissions.
  stmts.push(`delete from core.role_permission rp using core.permission p where p.id = rp.permission_id and p.module_id is not null${ids.length ? ` and p.module_id not in (${ids.join(', ')})` : ''};`);
  stmts.push('commit;');
  psql(db, superuser, stmts.join('\n'));
}

function manifests(tenantDir) {
  const { config } = loadTenant(tenantDir);
  return config.modules.filter((m) => !m.id.startsWith('core.'))
    .map((m) => JSON.parse(readFileSync(join(tenantDir, 'modules', m.id.split('.')[1], 'mandato.module.json'), 'utf8')));
}

/** Every migration this tenant's history must hold, with its file hash: core, then each enabled module (design 0004 §8,
 * `instance check`: recorded and unchanged). */
export function expectedMigrations(tenantDir) {
  const out = coreFiles().map((f) => ({ module: 'core', id: f, sha256: sha(readFileSync(join(CORE_DIR, f), 'utf8')) }));
  for (const m of localModules(tenantDir)) {
    if (!m.migrations || !existsSync(m.migrations)) continue;
    for (const f of readdirSync(m.migrations).filter((x) => x.endsWith('.sql')).sort()) {
      out.push({ module: m.id, id: f, sha256: sha(readFileSync(join(m.migrations, f), 'utf8')) });
    }
  }
  return out;
}

export function migrate(db, tenantDir, migrator = 'migrator') {
  const applied = new Map(psql(db, migrator, "select module_id || ':' || migration_id || '=' || sha256 from audit.migration_log")
    .split('\n').filter(Boolean).map((l) => l.split('=')));
  const steps = coreFiles().map((f) => ({ module: 'core', id: f, file: join(CORE_DIR, f), core: true }));
  for (const m of ordered(localModules(tenantDir))) {
    if (!m.migrations || !existsSync(m.migrations)) continue;
    for (const f of readdirSync(m.migrations).filter((x) => x.endsWith('.sql')).sort()) steps.push({ module: m.id, short: m.short, id: f, file: join(m.migrations, f) });
  }
  // A recorded migration of core or of an enabled module whose file is gone also aborts: history is forward-only.
  const present = new Set(steps.map((s) => `${s.module}:${s.id}`));
  const enabled = new Set(['core', ...localModules(tenantDir).map((m) => m.id)]);
  for (const key of applied.keys()) {
    const module = key.slice(0, key.indexOf(':'));
    if (enabled.has(module) && !present.has(key)) throw new Error(`migration ${key} was applied but its file is missing; migrations are forward-only`);
  }
  const done = [];
  for (const s of steps) {
    const text = readFileSync(s.file, 'utf8'); const hash = sha(text); const key = `${s.module}:${s.id}`;
    if (applied.has(key)) {
      if (applied.get(key) !== hash) throw new Error(`migration ${key} changed after it was applied (recorded ${applied.get(key)}, file ${hash}); migrations are forward-only`);
      continue;
    }
    if (s.core) {   // core migrations run at bootstrap as superuser; migrate only records 0001, which predates the log.
      if (s.id !== '0001_core.sql') throw new Error(`core migration ${s.id} is not applied; run mandato bootstrap as the superuser first`);
      psql(db, migrator, `begin; select audit.bind_migration('core', ${lit(s.id)}); select audit.record_migration('core', ${lit(s.id)}, ${lit(hash)}); commit;`);
      done.push(key); continue;
    }
    const bad = forbiddenStatements(text);
    if (bad.length) throw new Error(`migration ${key} rejected: ${bad.join(', ')}`);
    const tag = `m${randomBytes(12).toString('hex')}`;   // random dollar-quote tag; the file cannot close it
    if (text.includes(tag)) throw new Error(`migration ${key}: quoting tag collision, run again`);
    psql(db, migrator, `begin;
      select audit.bind_migration(${lit(s.module)}, ${lit(s.id)});
      set local role mod_${s.short}_owner;
      set local search_path = mod_${s.short}, pg_temp;
      do $${tag}_do$ begin execute $${tag}$${text}$${tag}$; end $${tag}_do$;
      reset role;
      select audit.record_migration(${lit(s.module)}, ${lit(s.id)}, ${lit(hash)});
      commit;`);
    done.push(key);
  }
  provisionSources(db, tenantDir, migrator);
  return done;
}

// Design 0003 §6.1: one core.data_source row per tenant.yaml connector. name and terms_url are placeholders that the
// connector runner replaces from the manifest on the first run; existing rows are never changed here.
function provisionSources(db, tenantDir, migrator) {
  const { config } = loadTenant(tenantDir);
  const rows = (config.connectors ?? []).map((c) => `(${lit(c.source_id)}, ${lit(c.source_id)}, '', ${lit(c.schedule)})`);
  if (!rows.length) return;
  psql(db, migrator, `begin; select audit.bind_migration('core', 'sources');
    insert into core.data_source (source_id, name, terms_url, cadence) values ${rows.join(', ')} on conflict (source_id) do nothing;
    commit;`);
}

// Design 0004 §8: the instance row is registered once from tenant.yaml, as migrator under a migration lease.
// env is set on first registration and fixed afterwards (core.instance_env_fixed); a different slug or env aborts.
export function registerInstance(db, tenantDir, env, migrator = 'migrator') {
  if (!['local', 'staging', 'production'].includes(env)) throw new Error(`instance: unknown env ${env}`);
  const { config } = loadTenant(tenantDir);
  const i = config.instance;
  const cur = psql(db, migrator, 'select json_build_object(\'slug\', slug, \'env\', env, \'name\', display_name, \'version\', framework_version) from core.instance');
  if (cur) {
    const { slug, env: have, name, version } = JSON.parse(cur);
    if (slug !== i.slug) throw new Error(`instance: database belongs to '${slug}', tenant.yaml is '${i.slug}'`);
    if (have && have !== env) throw new Error(`instance: database is '${have}', not '${env}'`);
    if (have === env && name === i.display_name && version === FRAMEWORK_VERSION) return 'unchanged';
    psql(db, migrator, `begin; select audit.bind_migration('core', 'instance');
      update core.instance set env = ${lit(env)}, display_name = ${lit(i.display_name)}, framework_version = ${lit(FRAMEWORK_VERSION)};
      commit;`);
    return 'updated';
  }
  psql(db, migrator, `begin; select audit.bind_migration('core', 'instance');
    insert into core.instance (slug, display_name, house_acronym, uf, config_version, framework_version, env)
    values (${lit(i.slug)}, ${lit(i.display_name)}, ${lit(i.house.acronym)}, ${lit(i.house.uf)}, ${lit(String(config.schema_version))},
            ${lit(FRAMEWORK_VERSION)}, ${lit(env)});
    commit;`);
  return 'registered';
}
