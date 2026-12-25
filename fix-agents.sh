#!/usr/bin/env bash
# Switch Claude agents from the ACPX runner to the plain Claude CLI engine.
#
# Why: in the official Paperclip image the ACPX runner fails its own package
# check ("claude-agent-acp resolves outside the selected provider root"), so
# agents created in the UI fail their connection test. The `claude_local`
# adapter with engine=cli runs the container's `claude` directly and works.
#
# Safe to re-run. Agents already on claude_local are left alone. Each agent's
# previous config is saved in paperclip-data/agent-backups/ before it changes.
# Run it again after creating new Claude agents in the UI.
set -euo pipefail
cd "$(dirname "$0")"

docker inspect paperclip >/dev/null 2>&1 || { echo "Container 'paperclip' not found. Run ./setup.sh first."; exit 1; }

# The embedded database can take a moment after the container is healthy.
for i in $(seq 1 30); do
  if docker exec -i paperclip node - >/dev/null 2>&1 <<'JS'
const {Client}=require('/app/node_modules/.pnpm/pg@8.18.0/node_modules/pg');
(async()=>{const c=new Client({host:'127.0.0.1',port:54329,user:'paperclip',password:'paperclip',database:'paperclip'});
await c.connect();await c.query('select 1');await c.end();})().catch(()=>process.exit(1));
JS
  then break; fi
  [ "$i" = 30 ] && { echo "Database not reachable after 60s."; exit 1; }
  sleep 2
done

docker exec -i paperclip node - <<'JS'
const {Client}=require('/app/node_modules/.pnpm/pg@8.18.0/node_modules/pg');
const fs=require('fs');
(async()=>{
  const c=new Client({host:'127.0.0.1',port:54329,user:'paperclip',password:'paperclip',database:'paperclip'});
  await c.connect();
  const {rows}=await c.query(
    "select id,name,adapter_config from agents where adapter_type='paperclip_runner' and adapter_config->>'provider'='acpx' and adapter_config->>'acpxAgent'='claude'");
  if(!rows.length){console.log('No ACPX Claude agents to switch.');await c.end();return;}
  fs.mkdirSync('/paperclip/agent-backups',{recursive:true});
  for(const a of rows){
    fs.writeFileSync(`/paperclip/agent-backups/${a.id}.json`,JSON.stringify({adapter_type:'paperclip_runner',adapter_config:a.adapter_config},null,2));
    const old=a.adapter_config;
    const cfg={engine:'cli',timeoutSec:0,graceSec:15,dangerouslySkipPermissions:old.acpxPermissionMode==='approve-all'};
    if(old.model)cfg.model=old.model;
    await c.query("update agents set adapter_type='claude_local',adapter_config=$2,updated_at=now() where id=$1 and adapter_type='paperclip_runner'",[a.id,cfg]);
    console.log(`Switched agent "${a.name}" to the Claude CLI engine.`);
  }
  await c.end();
})().catch(e=>{console.error(e.message);process.exit(1)});
JS
