// Offline integration harness. PostgreSQL runs in memory. No network or external credentials.
import { PGlite } from '@electric-sql/pglite';
import { pgcrypto } from '@electric-sql/pglite/contrib/pgcrypto';
import Ajv from 'ajv/dist/2020.js';
import formats from 'ajv-formats';
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { createInterface } from 'node:readline';

const root = resolve(process.env.GANADEROV_WEB || '../web');
const read = file => readFileSync(resolve(root, file),'utf8').replaceAll('\r\n','\n');
const manifest = JSON.parse(read('backend/release-manifest.json'));
const db = new PGlite({extensions:{pgcrypto}});
const owner = '11111111-1111-4111-8111-111111111111';
const worker = '11111111-1111-4111-8111-111111111112';
const files = [manifest.baseSchema,...manifest.migrations];
const validateWith = new Ajv({strict:false,allErrors:true});
formats(validateWith);
let validate, location = 'bootstrap';
async function setup(){
  await db.exec(`
    create role anon;
    create role authenticated;
    create role service_role;
    create schema auth;
    create schema storage;
    create schema extensions;
    grant usage on schema public, storage, auth, extensions to anon, authenticated, service_role;
    alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
    create table auth.users(id uuid primary key, email text, banned_until timestamptz,deleted_at timestamptz,raw_user_meta_data jsonb);
    create table auth.sessions(id uuid primary key,user_id uuid,not_after timestamptz);
    create function auth.uid() returns uuid language sql stable as $fn$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $fn$;
    create function auth.jwt() returns jsonb language sql stable as $fn$ select nullif(current_setting('request.jwt.claims',true),'')::jsonb $fn$;
    create table storage.buckets(id text primary key,name text,public boolean);
    create table storage.objects(id uuid default gen_random_uuid(),bucket_id text,name text,metadata jsonb,owner_id text,owner uuid, unique(bucket_id,name));
    alter table storage.objects enable row level security;
    grant select,insert,delete,update on storage.objects to authenticated;
    create function storage.foldername(text) returns text[] language sql immutable as $fn$
        select (string_to_array($1,'/'))[1:array_length(string_to_array($1,'/'),1)-1] $fn$;
    -- PGlite has no pg_jsonschema. Ajv validates the final JSON schema before each RPC.
    -- SQL requires the exact validated body so unexpected calls cannot skip validation.
    create function extensions.jsonb_matches_schema(json,jsonb) returns boolean language sql stable as $fn$
      select coalesce($2=nullif(current_setting('fixture.validated',true),'')::jsonb,false) $fn$;
  `);
  for(const file of files){
    location=file.path;
    let source=read(file.path);
    const hash = createHash('sha256').update(source).digest('hex');
    if (hash!==file.sha256) throw new Error('Unexpected SQL revision '+location+' '+hash);
    const schema = source.match(/\$schema\$([\s\S]*?)\$schema\$/);
    if (schema) validate = validateWith.compile(JSON.parse(schema[1]));
    source=source.replace(/create extension if not exists pg_jsonschema with schema extensions;/gi,'');
    await db.exec(source);
  }
  if(!validate)throw new Error('Missing schema');
  location='fixtures';
  await db.query("insert into auth.users(id,email) values($1,'duena@example.invalid'),($2,'campo@example.invalid')",[owner,worker]);
  await db.query("insert into public.ranches(owner_id,display_name) values($1,'Rancho temporal')",[owner]);
  await db.query("insert into public.ranch_members(owner_id,user_id,display_name,role,status) values($1,$1,'Andrea','owner','active'),($1,$2,'Carlos','worker','active')",[owner,worker]);
}
// An in-memory IndexedDB instance hosts the unmodified Web queue. The
// transport and identities are local fixtures, shared with the Dart client.
let web;
async function webDevice() {
  if (web) return web;
  const {indexedDB} = await import('fake-indexeddb');
  const load = file => import(pathToFileURL(resolve(root,'sync',file)).href);
  const outbox = await load('universal-outbox.mjs');
  const {pullFromIndexedDB} = await load('pull-v1.mjs');
  const projectUrl='https://fixture.invalid';
  const dbName = 'ganadero-local-account-'+encodeURIComponent(projectUrl)+'-'+owner+'-ranch-'+owner;
  const database = await new Promise((accept,reject) => {
    const req = indexedDB.open(dbName,8);
    req.onupgradeneeded = () => {
      for (const name of ['syncMeta','operationOutbox','photoUploads']) {
        req.result.createObjectStore(name,{keyPath:'id'});
      }
    };
    req.onsuccess=()=>accept(req.result);
    req.onerror=()=>reject(req.error);
  });
  const scope={database,userId:owner,ownerId:owner,deviceId:crypto.randomUUID()};
  const cloud={
    supabaseUrl:projectUrl,
    rpc:async(action,args)=>({data:await rpc({action,args}),error:null}),
  };
  const pull=()=>pullFromIndexedDB(scope,cloud,()=>{});
  const write=async ({action,entityId,changes})=>{
    if(!['animal.create','animal.update','event.create'].includes(action))throw Error('Unsupported test write');
    const baseRevision=action.endsWith('.create')?null:(await rpc({
      action:'sync_read_entity',args:{p_owner:owner,p_kind:outbox.entityKind(action),p_id:entityId},
    })).revision;
    const operation={
      protocolVersion:1,operationId:crypto.randomUUID(),ownerId:owner,deviceId:scope.deviceId,
      action,entityId,baseRevision,capturedAt:new Date().toISOString(),changes,
    };
    await outbox.enqueueUniversalBatch(database,scope,[{operation}]);
    const summary=await outbox.deliverUniversal({
      ...scope,manual:true,sendOperation:p_operation=>rpc({action:'sync_apply_operation',args:{p_operation}}),
    });
    const entry=(await outbox.readQueue(database,scope)).find(row=>row.id===operation.operationId);
    if(entry.state!=='confirmed'||summary.sent!==1||summary.pending!==0){
      throw Error('Web outbox did not confirm '+entry.state+' '+entry.code);
    }
    return entry.receipt.status;
  };
  return web={pull,write};
}
// Only these functions, parameters and local fixture identities are accepted.
const calls = {
  get_my_ranch_context:[],
  sync_pull_changes:['p_owner','p_after','p_epoch','p_limit'],
  sync_read_entities:['p_owner','p_entities'],
  sync_read_entity:['p_owner','p_kind','p_id'],
  sync_apply_operation:['p_operation'],
};
async function rpc({action,args={},actor=owner}){
  if(![owner,worker].includes(actor))throw Error('Unknown fixture');
  if(actor===owner && action==='web_pull')return (await webDevice()).pull();
  if(actor===owner && action==='web_write')return (await webDevice()).write(args);
  if(action==='web_backup_scan'){
    const {backupRecoverySource,scanRecoverySource} = await import(pathToFileURL(resolve(root,'sync/legacy-recovery.mjs')).href);
    const projectUrl='https://fixture.invalid';
    const scope={
      userId:actor,ownerId:owner,deviceId:'22222222-2222-4222-8222-222222222222',
      database:{name:'ganadero-local-account-'+encodeURIComponent(projectUrl)+'-'+actor+'-ranch-'+owner},
    };
    const scan=await scanRecoverySource(backupRecoverySource(args),{scope,projectUrl,claimedBy:actor});
    return scan.entries.map(({kind,id,originalError,originalBytes})=>({kind,id,originalError,originalBytes}));
  }
  return await db.transaction(async t=>{
    const claims = JSON.stringify({sub:actor,role:'authenticated',email:actor===owner?'duena@example.invalid':'campo@example.invalid'});
    await t.query("select set_config('request.jwt.claim.sub',$1,true),set_config('request.jwt.claims',$2,true)",[actor,claims]);
    if(action==='sync_apply_operation'){
      if(!validate(args.p_operation)) throw Error('JSON schema '+JSON.stringify(validate.errors));
      await t.query("select set_config('fixture.validated',$1,true)",[JSON.stringify(args.p_operation)]);
    }
    await t.exec('set local role authenticated');
    if(action==='upload'){
      await t.query("insert into storage.objects(bucket_id,name,metadata,owner_id,owner) values('animal-photos',$1,$2,$3::uuid::text,$3::uuid)",[args.path,JSON.stringify({mimetype:args.mime,size:args.size}),actor]);
      return {Key:args.path};
    }
    if(action==='animal_sync_records'){
      const res=await t.query("select animal_id,deleted_at from public.animal_sync_records where owner_id=$1 and deleted_at is not null",[owner]);
      return res.rows;
    }
    if(!Object.hasOwn(calls,action)) throw Error('Unexpected action '+action);
    const names=calls[action].filter(k=>Object.hasOwn(args,k));
    if(names.length!==Object.keys(args).length) throw Error('Unexpected parameters for '+action);
    const values=names.map(k=>args[k]!=null && typeof args[k]==='object'?JSON.stringify(args[k]):args[k]);
    const sql='select public.'+action+'('+names.map((k,i)=>k+' => $'+(i+1)).join(',')+') as result';
    return (await t.query(sql,values)).rows[0].result;
  });
}
function error(e){return {error:[location,e.message,e.detail,e.where].filter(Boolean).join(' ').slice(0,900)}}
try{
  await setup();
  location='api';
  if(process.argv.includes('--check')){
    console.log(JSON.stringify(await rpc({action:'get_my_ranch_context'})));
  }else{
    console.log(JSON.stringify({ready:true}));
    for await (const line of createInterface({input:process.stdin})){
      try {console.log(JSON.stringify({value:await rpc(JSON.parse(line))}));}
      catch(e){console.log(JSON.stringify(error(e)))}
    }
  }
}catch(e){console.log(JSON.stringify(error(e)));process.exitCode=1}
finally{await db.close()}
