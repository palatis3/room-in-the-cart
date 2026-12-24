import test from 'node:test';
import assert from 'node:assert/strict';
import {randomBytes} from 'node:crypto';
import pg from 'pg';
import {createHTTPServer} from '../dist/http.js';
import {HouseholdRepository} from '../dist/repository.js';
import {tokenHash} from '../dist/database.js';
import {errandConfiguration} from '../dist/guest-errand.js';

const token = () => randomBytes(32).toString('hex');
test('anonymous guest errands are isolated, expiring, revocable and one-shot', async t => {
  assert.equal(errandConfiguration({}),undefined);
  assert.throws(() => errandConfiguration({GUEST_ERRANDS_ENABLED:'true'}));
  const admin = new pg.Pool({connectionString:process.env.TEST_ADMIN_DATABASE_URL});
  const runtime = new pg.Pool({connectionString:process.env.TEST_DATABASE_URL});
  const options = {repository:new HouseholdRepository(runtime,{allowChildNetwork:false,noticeVersion:'test'})};
  const server = createHTTPServer(options);
  await new Promise(resolve => server.listen(0,'127.0.0.1',resolve));
  t.after(async () => {
    await new Promise(resolve => server.close(resolve));
    await Promise.all([admin.end(),runtime.end()]);
  });
  options.webOrigin = 'http://127.0.0.1:' + server.address().port;
  const page = options.webOrigin + '/v1/errand';
  async function post(action,body,status = 200,headers = {}) {
    const result = await fetch(page+'/'+action,{method:'POST',headers:{'Content-Type':'application/json',...headers},body:JSON.stringify(body)});
    const data = await result.json();
    if(status === null) return result.status;
    assert.equal(result.status,status,JSON.stringify(data));
    return data;
  }
  const items = [{name:'Milk',amount:{n:2,d:1,unit:'liter'}},{name:'Huevos'},{name:'Arroz'}];
  const owner = token(), create = {reviewed:true,items,owner};
  assert.equal((await fetch(page)).status,404);
  await post('create',create,404);
  options.errandLimitKey = token();
  const html = await fetch(page);
  assert.equal(html.status,200);
  assert.equal(html.headers.get('cache-control'),'no-store');
  assert.match(html.headers.get('content-security-policy'),/frame-ancestors 'none'/);
  assert.equal(html.headers.get('referrer-policy'),'no-referrer');
  assert.equal((await fetch(page+'?path=errand')).status,200);
  for (const suffix of ['?path=errand/open','?path=errand&guest=unwanted','?path=errand&path=errand','?guest=test'])
    assert.equal((await fetch(page+suffix)).status,404);
  await assert.rejects(runtime.query('SELECT * FROM ritc.guest_errand'),{code:'42501'});
  await post('create',{...create,shopID:token()},422);
  await post('create',{...create,items:[{name:'Milk',notes:'private'}]},422);
  await post('create',{...create,items:[{name:'123 Main Street'}]},422);
  await post('create',{...create,items:[{name:'Milk',amount:{n:1,d:1,unit:'Main Street'}}]},422);
  await post('create',{...create,items:Array(13).fill(items[0])},422);
  await post('create',create,403,{Origin:'https://other.invalid'});
  await post('create',create,404,{Cookie:'ritc_session=not-needed'});
  const branded = 'https://api.example.org';
  options.errandOrigin = branded;
  await post('create',create,403,{Origin:options.webOrigin});
  await post('create',create,403,{Origin:branded+'.other.invalid'});
  await post('create',create,404,{Origin:branded,Cookie:'unexpected=1'});
  for (const path of ['/health','/v1/auth/session','/v1/errands']) {
    const response = await fetch(options.webOrigin+path,{headers:{Origin:branded}});
    assert.equal(response.status,403);
  }
  assert.equal((await fetch(options.webOrigin+'/health',{headers:{Origin:options.webOrigin}})).status,200);
  const {guest,expires} = await post('create',create);
  assert.deepEqual((await post('open?path=errand%2Fopen',{guest},200,{Origin:branded})).items,items);
  await post('open?path=errand/reply',{guest},404,{Origin:branded});
  assert.ok(expires > Date.now()/1000 && expires <= Date.now()/1000+3600);
  assert.notEqual(guest,owner);
  assert.deepEqual(await post('open',{guest}),{items,expires});
  await post('review',{owner:guest},410);
  await post('revoke',{owner:guest},410);
  await post('open',{guest:owner},410);
  const answers = ['found','short','skipped'];
  await post('reply',{guest,answers:['found']},410);
  await post('reply',{guest,answers:['untrusted text']},422);
  assert.deepEqual(await post('review',{owner}),{answers:null,expires});
  const concurrent = await Promise.all([post('reply',{guest,answers},null),post('reply',{guest,answers},null)]);
  assert.deepEqual(concurrent.sort(), [200,410]);
  await post('open',{guest},410);
  assert.deepEqual(await post('review',{owner}),{answers,expires});
  await post('accept',{owner,answers:['short','short','skipped']},410);
  await post('accept',{owner,answers});
  await post('review',{owner},410);
  await post('accept',{owner,answers},410);
  await post('create',create,409);
  options.errandLimitKey = token();
  const next = token();
  const revoked = await post('create',{...create,owner:next});
  await post('revoke',{owner:next});
  await post('reply',{guest:revoked.guest,answers},410);
  await post('open',{guest:revoked.guest},410);
  const last = token();
  const expired = await post('create',{...create,owner:last});
  await admin.query("UPDATE ritc.guest_errand SET expires_at=clock_timestamp() WHERE owner_hash=$1",[tokenHash(last)]);
  await post('reply',{guest:expired.guest,answers},410);
  await post('open',{guest:expired.guest},410);
  await post('review',{owner:last},410);
  await post('create',{...create,owner:token()});
  await post('create',{...create,owner:token()});
  await post('create',{...create,owner:token()},429);
  // Exercise the actual scheduled entry point, not just the deadline on reads.
  // Roll back other maintenance work in the disposable database.
  const audit = await admin.connect();
  try {
    await audit.query('BEGIN');
    const bucket = 'expired-test:' + token();
    await audit.query('INSERT INTO ritc.guest_errand_limit VALUES ($1,1,now()-interval \'1 hour\')',[bucket]);
    const liveCount = async () => (await audit.query(
      'SELECT count(*)::int AS n FROM ritc.guest_errand WHERE items IS NOT NULL AND expires_at>now()')).rows[0].n;
    const before = await liveCount();
    assert.ok(before > 0);
    await audit.query('SELECT * FROM ritc.maintenance_prepare_auth(100)');
    assert.equal((await audit.query('SELECT 1 FROM ritc.guest_errand WHERE owner_hash=$1',[tokenHash(last)])).rowCount,0);
    assert.equal((await audit.query('SELECT 1 FROM ritc.guest_errand_limit WHERE bucket=$1',[bucket])).rowCount,0);
    assert.equal(await liveCount(),before);
  } finally { await audit.query('ROLLBACK'); audit.release(); }
});
