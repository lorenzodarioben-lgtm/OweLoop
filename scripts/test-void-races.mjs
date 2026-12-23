// Two-session races between a void and a change that must stop it. pgTAP
// runs in one session and PostgREST cannot hold a transaction open, so each
// scenario drives two psql sessions inside the disposable check database.
import assert from 'node:assert/strict';
import {spawn,spawnSync} from 'node:child_process';
import {randomBytes,randomUUID} from 'node:crypto';
import {writeSync} from 'node:fs';
import {setTimeout as sleep} from 'node:timers/promises';
import {isDeepStrictEqual} from 'node:util';
const container=process.env.OWELOOP_DB_CONTAINER||'';
assert.match(container,/^supabase_db_oweloop-check-[0-9a-f]{10}$/,'Void races run only against the isolated check stack created by check-local.ps1.');
const context=spawnSync('docker',['context','inspect'],{encoding:'utf8',timeout:20000,windowsHide:true});
assert.equal(context.status,0,'Docker must be available.');
const endpoint=process.env.DOCKER_HOST||JSON.parse(context.stdout)[0].Endpoints.docker.Host;
// assert.ok, because a failed assert.match would print the endpoint.
assert.ok(/^(npipe:|unix:|tcp:\/\/(127\.0\.0\.1|localhost)(:|\/|$))/.test(endpoint),'A local Docker engine is required.');
const expectedScenarios=10;
const stepLimitMs=20000,blockLimitMs=10000,closeLimitMs=3000,totalLimitMs=120000;
// The server ends a stuck statement or abandoned transaction even if its client is killed.
const serverLimits='-c statement_timeout=15000 -c idle_in_transaction_session_timeout=30000';
const run=randomBytes(5).toString('hex');
const sessions=new Set();

class Session {
  constructor(name,...psqlOptions) {
    this.name=name;this.output='';this.errors='';this.steps=0;this.open=true;
    this.child=spawn('docker',['exec','-i','-e',`PGAPPNAME=${name}`,'-e',`PGOPTIONS=${serverLimits}`,container,'psql','-U','postgres','-d','postgres','-X','-q','-A','-t',...psqlOptions],{windowsHide:true});
    sessions.add(this);
    const ended=()=>{this.open=false;sessions.delete(this);};
    this.child.on('error',error=>{this.errors+=error.message;ended();});
    this.child.on('close',ended);
    this.child.stdin.on('error',()=>{});
    this.child.stdout.setEncoding('utf8').on('data',data=>{this.output+=data;});
    this.child.stderr.setEncoding('utf8').on('data',data=>{this.errors+=data;});
  }
  // Resolves with the rows and the status psql reports for the last statement.
  async run(sql) {
    const tag=`@@${++this.steps}@@`;
    const marker=new RegExp(`^${tag} (true|false) (\\S+) ?(.*)\\n`,'m');
    this.child.stdin.write(`${sql}\n\\echo ${tag} :ERROR :SQLSTATE :LAST_ERROR_MESSAGE\n`);
    const deadline=Date.now()+stepLimitMs;
    for(;;) {
      const found=this.output.match(marker);
      if(found) {
        const rows=this.output.slice(0,found.index).trim();
        this.output=this.output.slice(found.index+found[0].length);
        return {rows,error:found[1]==='true'?`${found[2]}: ${found[3]}`:null};
      }
      if(!this.open) throw new Error(`session ${this.name} ended early: ${this.errors.trim()||'no error output'}`);
      if(Date.now()>deadline) throw new Error(`session ${this.name} did not answer within ${stepLimitMs} ms`);
      await sleep(20);
    }
  }
  async must(sql) {
    const {rows,error}=await this.run(sql);
    if(error) throw new Error(`session ${this.name} failed: ${error}`);
    return rows;
  }
  async close() {
    this.child.stdin.end();
    const deadline=Date.now()+closeLimitMs;
    while(this.open&&Date.now()<deadline) await sleep(20);
    if(this.open) this.child.kill('SIGKILL');
  }
}

const beginAs=user=>`begin; select set_config('request.jwt.claim.sub','${user}',true); set local role authenticated;`;
const lastJson=rows=>JSON.parse(rows.split('\n').at(-1));

async function createFixture(admin) {
  const owner=randomUUID(),manager=randomUUID(),group=randomUUID(),member=randomUUID();
  const account=(id,label)=>`('${id}','00000000-0000-0000-0000-000000000000','authenticated','authenticated','void-race-${label}-${id}@example.test','not-a-login',now(),'{}','{}',now(),now())`;
  const created=lastJson(await admin.must(`
    insert into auth.users(id,instance_id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
      values ${account(owner,'owner')},${account(manager,'manager')};
    ${beginAs(manager)} select public.complete_profile('Race manager'); commit;
    ${beginAs(owner)} select public.complete_profile('Race owner');
    insert into public.groups(id,name,currency_code) values('${group}','Void race','AUD'); commit;
    insert into public.group_members(id,group_id,user_id,display_name,role) values('${member}','${group}','${manager}','Race manager','member');
    select id as owner_member from public.group_members where group_id='${group}' and user_id='${owner}' \\gset
    ${beginAs(owner)} select public.set_group_member_role('${group}','${member}','admin');
    select public.create_expense('${group}','Void race dinner',1000,now(),
      jsonb_build_array(jsonb_build_object('member_id',:'owner_member','amount_minor',1000)),
      jsonb_build_array(jsonb_build_object('member_id',:'owner_member','amount_minor',500),jsonb_build_object('member_id','${member}','amount_minor',500)),
      gen_random_uuid()); commit;
    ${beginAs(manager)} select public.record_settlement('${group}','${member}',:'owner_member',500,now(),gen_random_uuid()); commit;
    select id as expense from public.expenses where group_id='${group}' \\gset
    select id as settlement from public.settlements where group_id='${group}' \\gset
    select json_build_object('expense',:'expense','settlement',:'settlement',
      'canVoid',app_private.can_manage_expense(:'expense','${manager}') and app_private.can_manage_settlement(:'settlement','${manager}'));`));
  // Otherwise a refusal could come from a fixture that never had the authority to lose.
  if(created.canVoid!==true) throw new Error('fixture: the manager could not void both records before the race');
  return {owner,manager,group,member,...created};
}

const readState=async(admin,f)=>lastJson(await admin.must(`select json_build_object(
  'expense',(select status from public.expenses where id='${f.expense}'),
  'expenseVoidedBy',(select coalesce(json_agg(acting_user_id),'[]') from public.expense_events where expense_id='${f.expense}' and event_type='expense_voided'),
  'groupArchived',(select archived_at is not null from public.groups where id='${f.group}'),
  'settlementVoided',(select voided_at is not null from public.settlements where id='${f.settlement}'),
  'manager',(select json_build_object('linked',user_id is not null,'role',role,'removed',removed_at is not null) from public.group_members where id='${f.member}'));`));

// True only while the void waits on a lock held by the first session's open transaction.
async function waitUntilBlocked(admin,first,second,settled) {
  const deadline=Date.now()+blockLimitMs;
  while(!settled()&&Date.now()<deadline) {
    const rows=await admin.must(`select exists(select 1 from pg_stat_activity waiter join pg_stat_activity holder on holder.pid=any(pg_blocking_pids(waiter.pid))
      where waiter.application_name='${second.name}' and waiter.wait_event_type='Lock'
        and holder.application_name='${first.name}' and holder.state='idle in transaction');`);
    if(rows==='t') return true;
    await sleep(50);
  }
  return false;
}

const remove=f=>`${beginAs(f.owner)} select public.remove_group_member('${f.group}','${f.member}');`;
const demote=f=>`${beginAs(f.owner)} select public.set_group_member_role('${f.group}','${f.member}','member');`;
const archive=f=>`${beginAs(f.owner)} select public.archive_group('${f.group}');`;
const deleteAccount=f=>`begin; delete from auth.users where id='${f.manager}';`;
const voidExpense=f=>`select public.void_expense('${f.expense}');`;
const voidSettlement=f=>`select public.void_settlement('${f.settlement}');`;
const byOwner=action=>f=>`${beginAs(f.owner)} ${action(f)}`;
const expenseRefused='P0001: Only an active expense manager can void this expense';
const settlementRefused='P0001: Only an active settlement manager can void this settlement';
const active={linked:true,role:'admin',removed:false};
const removed={linked:true,role:'admin',removed:true};
const demoted={linked:true,role:'member',removed:false};
const deleted={linked:false,role:'member',removed:true};
const untouched={expense:'posted',expenseVoidedBy:[],settlementVoided:false,groupArchived:false};
const scenarios=[
  {name:'expense void against removal',first:remove,second:voidExpense,outcome:expenseRefused,state:()=>({...untouched,manager:removed})},
  {name:'expense void against account deletion',first:deleteAccount,second:voidExpense,outcome:expenseRefused,state:()=>({...untouched,manager:deleted})},
  {name:'expense void against demotion',first:demote,second:voidExpense,outcome:expenseRefused,state:()=>({...untouched,manager:demoted})},
  {name:'expense void after a committed removal',sequential:true,first:remove,second:voidExpense,outcome:expenseRefused,state:()=>({...untouched,manager:removed})},
  {name:'expense void against another expense void',first:byOwner(voidExpense),second:voidExpense,outcome:'P0001: Expense is already voided',state:f=>({...untouched,expense:'voided',expenseVoidedBy:[f.owner],manager:active})},
  {name:'settlement void against removal',first:remove,second:voidSettlement,outcome:settlementRefused,state:()=>({...untouched,manager:removed})},
  {name:'settlement void against account deletion',first:deleteAccount,second:voidSettlement,outcome:settlementRefused,state:()=>({...untouched,manager:deleted})},
  {name:'settlement void against another settlement void',first:byOwner(voidSettlement),second:voidSettlement,outcome:'P0001: Settlement is already voided',state:()=>({...untouched,settlementVoided:true,manager:active})},
  {name:'expense void against archiving',first:archive,second:voidExpense,outcome:'P0001: Expenses cannot be changed in an archived group',state:()=>({...untouched,groupArchived:true,manager:active})},
  {name:'settlement void against archiving',first:archive,second:voidSettlement,outcome:'P0001: Settlements cannot be changed in an archived group',state:()=>({...untouched,groupArchived:true,manager:active})},
];

async function runScenario(scenario,number) {
  const opened=[];
  const open=(role,...options)=>{const session=new Session(`void-race-${run}-${number}-${role}`,...options);opened.push(session);return session;};
  try {
    const admin=open('admin','-v','ON_ERROR_STOP=1');
    const f=await createFixture(admin);
    const first=open('first'),second=open('second');
    const differences=[];
    await first.must(scenario.first(f));
    if(scenario.sequential) await first.must('commit;');
    await second.must(beginAs(f.manager));
    let settled=false;
    const attempt=second.run(scenario.second(f)).then(value=>({value}),failure=>({failure})).finally(()=>{settled=true;});
    if(!scenario.sequential) {
      if(!await waitUntilBlocked(admin,first,second,()=>settled)) differences.push('the void did not wait on the first session while its transaction was open');
      await first.must('commit;');
    }
    const {value,failure}=await attempt;
    if(failure) throw failure;
    const committed=await second.run('commit;');
    const outcome=value.error||committed.error||'the void succeeded';
    if(outcome!==scenario.outcome) differences.push(`expected "${scenario.outcome}", got "${outcome}"`);
    const expected=scenario.state(f),actual=await readState(admin,f);
    for(const key of Object.keys(expected)) {
      if(!isDeepStrictEqual(actual[key],expected[key])) differences.push(`${key}: expected ${JSON.stringify(expected[key])}, got ${JSON.stringify(actual[key])}`);
    }
    return differences;
  } catch(error) {
    return [error.message];
  } finally {
    await Promise.all(opened.map(session=>session.close()));
  }
}

// Unreferenced: it fires only while something, such as a stuck child, keeps Node alive.
setTimeout(()=>{
  for(const session of sessions) session.child.kill('SIGKILL');
  writeSync(2,`FAIL: void races did not finish within ${totalLimitMs} ms.\n`);
  process.exit(1);
},totalLimitMs).unref();

let passed=0;
for(const [index,scenario] of scenarios.entries()) {
  const differences=await runScenario(scenario,index+1);
  if(differences.length===0) passed++;
  else console.error(`FAIL: void race ${index+1} (${scenario.name}): ${differences.join('; ')}`);
}
if(passed===expectedScenarios&&scenarios.length===expectedScenarios) {
  console.log(`PASS: ${passed} void race scenarios; a void that waited on a removal, demotion, deletion, archive or earlier void was judged on the committed result.`);
} else {
  console.error(`FAIL: ${passed} of ${expectedScenarios} expected void race scenarios met the contract.`);
  process.exitCode=1;
}
