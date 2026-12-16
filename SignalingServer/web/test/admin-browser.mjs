// Local fixtures only. Test the built /admin/ bundle, never a live admin session.
import { createRequire } from 'node:module'
import { existsSync, mkdirSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { preview } from 'vite'

const require = createRequire(import.meta.url)
const { chromium } = (() => {
  try { return require('playwright') }
  catch { return require('../../../WebClient/node_modules/playwright') }
})()

export const output = fileURLToPath(new URL('../../../output/admin-review/', import.meta.url))
export const stamp = '2026-12-16T08:30:00Z'
export const defaults = {
  site_name: 'QuickDesk', site_enabled: true, turn_credential_ttl: 86400,
  turn_urls: 'turn:rtc.example.com:3478?transport=udp\nturns:rtc.example.com:5349',
  stun_urls: 'stun:rtc.example.com:3478', allowed_origins: 'https://desk.example.com',
  api_key: 'test-key', turn_auth_secret: 'test-turn', sms_access_key_secret: 'test-sms',
  admin_ip_whitelist: '', updated_at: stamp
}
export const preset = {
  min_version: '4.2.0', webclient_url: 'https://desk.example.com',
  notice: JSON.stringify({ zh_CN: '周六 02:00 至 03:00 维护，<a href="https://example.com">查看详情</a>', en_US: 'Scheduled maintenance', other: 'keep' }),
  links: JSON.stringify({ zh_CN: [{ text:'帮助中心', icon:'e897', url:'https://example.com/help' },
    { text:'软件下载', icon:'e896', url:'https://example.com/download' }], en_US: [] }), updated_at: stamp
}
export const devices = Array.from({length:53}, (_,i) => ({
  id:i + 1, device_id: String(803205601 + i), device_uuid:'ea95203a-4ac4-44a8-9e79-' + (100000000012 + i),
  device_name:['前台收银机','仓库工作站','前台接待','设计组 · 工作站','测试手机','远程会议室'][i % 6] + ' ' + String(i+1).padStart(2, '0'),
  os:['Windows','Windows','macOS','macOS','Android','Windows'][i%6], os_version:['11','10','15.1','14.6','14','11'][i%6],
  app_version: i % 5 ? '4.4.0.1' : '4.3.2.0', online: i%3 !== 0, logged_in: i % 3 !== 0,
  offline_reason: i%3 ? '' : (i%2 ? 'heartbeat_missing' : 'ws_disconnected'),
  presence:{ heartbeat: i%3 !== 0 || i%2 === 0, ws_count: i%3 || i%2 ? 1 : 0 },
  last_seen_at: new Date(Date.parse(stamp) - i*721000).toISOString(), created_at: '2026-11-10T00:00:00Z',
}))
export function fixture(path, params) {
  switch (path) {
    case 'admin/branding':
    case 'settings/public': return {site_name:'QuickDesk',site_enabled:true}
    case 'admin/settings': return {...defaults,client_ip:'192.0.2.3',can_edit:true}
    case 'admin/preset': return preset
    case 'admin/groups': return { items:[{id:7,name:'华东门店',color:'#2762dc',device_count:9,created_at:stamp}] }
    case 'admin/system/status':return {cpu_percent:22.3,mem_used:5500000000,mem_total:16900000000,go_version:'go1.24',uptime_seconds:98696,num_goroutines:426}
    case 'admin/recordings:storage':return {total_bytes:2234083333,artifact_count:124,retention_days:30}
    case 'admin/system/logs': return {items:[{name:'signaling.log',size_bytes:1350383,modified_at:stamp},{name:'postgresql.log',size_bytes:282972,modified_at:stamp}]}
    case 'admin/webhooks': return {supported_events:['device.online.changed','session.revoked'],items:[{id:1,name:'门店在线状态',url:'https://events.example.com',url_fingerprint:'a0c712ec',secret_set:true,events:'["device.online.changed"]',enabled:true,last_status:200,last_triggered:stamp}]}
    case 'admin/stats':return {users_total:349, devices_total:1286, devices_online:1073, devices_new_today:26,users_new_today:5,today_active_users:128}
    case 'admin/connections':return {current_connections:1337,websocket_connections:1337,signal_hosts:1073,signal_clients:182,event_streams:82,today_connections:608,api_requests_today:73413,
      api_window:{window_seconds:300,observed_seconds:300,slow_threshold_ms:1000,requests:7389,failed:39,client_errors:36,server_errors:3,server_error_rate:0.04,slow_requests:8,avg_ms:23.6,max_ms:1705,rps:24.63,
        trend:[701,865,598,752,693,818,686,824,746,706].map((requests,i)=>({requests,server_errors:i===5?3:0})),
        endpoints:[{method:'POST',path:'/v1/devices/:device_id/heartbeat',requests:7210,client_errors:0,server_errors:0,slow_requests:2,avg_ms:19.4,max_ms:1304},
        {method:'POST',path:'/v1/devices/:device_id/access/connect',requests:179,client_errors:36,server_errors:3,slow_requests:6,avg_ms:194,max_ms:1705}]}}
    case 'admin/trends': {
      const range=params.get('range')
      const step=range==='24h'?3600000:86400000
      const dates=Array.from({length:Number.parseInt(range,10)},(_,i)=>
        new Date(Math.floor(Date.parse(stamp)/step)*step - (Number.parseInt(range,10)-i-1)*step).toISOString())
      return {interval:range==='24h'?'hour':'day',
        ...Object.fromEntries(['devices','connections','users'].map((k,j)=>[k,dates.map((day,i)=>({
          day,count:Math.floor((Math.sin(i*.8+j)+1.45)*(j===1?27:8)+i%6)
        }))]))}
    }
    case 'admin/activity': return {items:devices.slice(0,7).map((d,i)=>({...d,status:i===1?'failed':i===3?'timeout':'success',error_msg:i===1?'HOST_OFFLINE':'',created_at:d.last_seen_at})),total:7}
    case 'admin/devices': {
      const {sort,order,cursor,limit,online,search,os} = Object.fromEntries(params)
      const start=Number(cursor||0), end=start+Number(limit||20)
      const rows=devices.filter(d=>(!os || d.os===os) && (!online||String(d.online)===online) && (!search||d.device_name.includes(search)||d.device_id.includes(search)))
      rows.sort((a,b)=>(order==='asc'?1:-1)*(Number(a[sort]>b[sort])-Number(a[sort]<b[sort]) || a.id-b.id))
      return {items:rows.slice(start,end),total:rows.length,next_cursor:rows.length>end?String(end):''}
    }
    default:
      if (path.startsWith('admin/devices/')) return devices.find(d=>d.device_id===path.split('/').pop()) || devices[0]
      return { items:[],total:0 }
  }
}

export async function withAdmin(work) {
  const server = await preview({base:'/admin/', preview:{host:'127.0.0.1',port:0,open:false},logLevel:'error'})
  let browser
  try {
    const exe = process.env.QD_BROWSER_EXECUTABLE || ['C:/Program Files/Google/Chrome/Application/chrome.exe',
      'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe'].find(existsSync)
    browser=await chromium.launch({headless:true,executablePath:exe})
    const origin='http://127.0.0.1:'+server.httpServer.address().port
    const page=await browser.newPage({locale:'zh-CN', viewport:{width:1366,height:845},timezoneId:'Asia/Shanghai'})
    page.setDefaultTimeout(8500)
    const errors=[], calls=[]
    page.on('pageerror',e=>errors.push(e.message))
    page.on('console',m=>{ if(m.type()==='error' && !m.text().startsWith('Failed to load resource')) errors.push(m.text()) })
    await page.addInitScript(()=>{
      localStorage.setItem('quickdesk_admin_access_token','mock-admin')
      localStorage.setItem('quickdesk_admin_info', JSON.stringify({username:'operator',id:9,role:'super_admin',totp_enabled:true}))
    })
    await page.route('**/*',async route=>{
      const url=new URL(route.request().url())
      if (url.origin!==origin) return route.abort()
      if (!url.pathname.startsWith('/v1/')) return route.continue()
      const path=url.pathname.slice(4)
      calls.push({path,method:route.request().method(),params:Object.fromEntries(url.searchParams),body:route.request().postData()})
      return route.fulfill({json:fixture(path,url.searchParams)})
    })
    const visit=async path=>{
      await page.goto(origin+'/admin/#/'+path)
      await page.waitForSelector(path==='login'?'.login-card':'.app-main > div')
      await page.waitForTimeout(350)
      const unknown=await page.locator('#app').evaluate(root=>[...new Set([...root.querySelectorAll('*')]
        .map(el=>el.localName).filter(tag=>tag.startsWith('el-')))])
      if (unknown.length) errors.push('Unregistered components: '+unknown.join(', '))
    }
    const shot=async name=>{
      mkdirSync(output,{recursive:true})
      await page.screenshot({path:output+name+'.png',animations:'disabled'})
    }
    await work({page,errors,calls,visit,shot,origin})
  } finally {
    await browser?.close()
    await server.close()
  }
}
