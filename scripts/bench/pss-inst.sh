#!/usr/bin/env bash
set -euo pipefail
exec python3 - "$@" <<'PY'
import collections,json,os,pathlib,sys,time
if len(sys.argv)!=2:
 raise SystemExit('Usage: pss-inst.sh <absolute-home>')
home=os.path.realpath(sys.argv[1]); needle=('HOME='+home).encode()
roles=collections.defaultdict(lambda:{'pss_kib':0,'rss_kib':0,'swap_pss_kib':0,'count':0,'pids':[]})
for p in pathlib.Path('/proc').iterdir():
 if not p.name.isdigit(): continue
 try:
  try: env=(p/'environ').read_bytes().split(b'\0')
  except PermissionError: continue
  if needle not in env:continue
  name=(p/'comm').read_text().strip()
  exe=os.path.basename(os.readlink(p/'exe'))
  if exe in ('QuickDesk','AppRun') or name=='AppRun': role='qt'
  elif exe=='quickdesk_host': role='host'
  elif exe=='quickdesk_client': role='client'
  elif exe=='quickdesk-mcp': role='mcp'
  elif exe=='quickdesk-skill-host' or '/skills/' in os.readlink(p/'exe'): role='skill'
  else: continue
  mem={}
  for line in (p/'smaps_rollup').read_text().splitlines():
   if ':' in line:
    k,_,v=line.partition(':')
    if k in ('Pss','Rss','SwapPss'):mem[k]=int(v.split()[0])
  if 'Pss' not in mem:raise RuntimeError('PSS unavailable for matched pid '+p.name)
  r=roles[role];r['pss_kib']+=mem['Pss'];r['rss_kib']+=mem['Rss'];r['swap_pss_kib']+=mem.get('SwapPss',0);r['count']+=1;r['pids'].append(int(p.name))
 except (FileNotFoundError,ProcessLookupError):continue
 except PermissionError as e:raise SystemExit('Cannot read memory for pid '+p.name+': '+str(e))
if not roles:raise SystemExit('No QuickDesk processes matched HOME '+home)
print(json.dumps({'timestamp':time.strftime('%Y-%m-%dT%H:%M:%S%z'),'home':home,'roles':dict(sorted(roles.items())),'total_swap_pss_kib':sum(r['swap_pss_kib'] for r in roles.values()),'total_pss_kib':sum(r['pss_kib'] for r in roles.values()),'total_rss_kib':sum(r['rss_kib'] for r in roles.values())},sort_keys=True))
PY
