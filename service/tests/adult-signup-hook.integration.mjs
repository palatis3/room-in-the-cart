import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import test from 'node:test';
import pg from 'pg';

test('the Auth hook admits only declared email signups and exposes no mobile-role function', async () => {
  const client = new pg.Client({connectionString: process.env.TEST_ADMIN_DATABASE_URL});
  await client.connect();
  try {
    await client.query('BEGIN');
    for (const role of ['anon', 'authenticated', 'supabase_auth_admin']) {
      const existing = await client.query('SELECT 1 FROM pg_roles WHERE rolname = $1', [role]);
      if (!existing.rowCount) await client.query('CREATE ROLE ' + role + ' NOLOGIN');
    }
    // The fixture controls the enclosing transaction so installation and test roles can be rolled back.
    const installer = await readFile(new URL('../auth-hooks/adult-signup.sql', import.meta.url), 'utf8');
    await client.query(installer.replace(/^BEGIN;$/m, '').replace(/^COMMIT;$/m, ''));

    for (const role of ['anon', 'authenticated', 'supabase_auth_admin']) {
      const {rows} = await client.query(`
        SELECT has_schema_privilege($1, 'ritc_auth_admission', 'USAGE') AS usage,
               has_function_privilege($1, 'ritc_auth_admission.before_user_created(jsonb)', 'EXECUTE') AS execute`, [role]);
      const allowed = role === 'supabase_auth_admin';
      assert.deepEqual(rows[0], {usage: allowed, execute: allowed});
    }

    await client.query('SET LOCAL ROLE supabase_auth_admin');
    const decide = async (metadata, provider = 'email') => {
      const event = {user: {email: 'adult@example.invalid', app_metadata: {provider}, user_metadata: metadata}};
      const result = await client.query('SELECT ritc_auth_admission.before_user_created($1) AS decision', [event]);
      return result.rows[0].decision;
    };
    assert.deepEqual(await decide({ritc_adult_signup: 'adult-18-v1'}), {});
    for (const invalid of [{}, {ritc_adult_signup: false}, {ritc_adult_signup: ['adult-18-v1']}, {ritc_adult_signup: 'adult-18-v0'}]) {
      assert.equal((await decide(invalid)).error.http_code, 403);
    }
    assert.equal((await decide({ritc_adult_signup: 'adult-18-v1'}, 'apple')).error.http_code, 403);
  } finally {
    await client.query('ROLLBACK');
    await client.end();
  }
});
