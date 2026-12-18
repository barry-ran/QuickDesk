import assert from 'node:assert/strict'
import { after, before, test } from 'node:test'
import { createHmac } from 'node:crypto'
import { fileURLToPath } from 'node:url'
import { existsSync } from 'node:fs'
import { chromium } from 'playwright'
import { preview, createServer } from 'vite'
import { makeLanFixture } from '../lanFixture.mjs'

let browser, server, base
before(async () => {
  const root = fileURLToPath(new URL('../../', import.meta.url))
  const bind = { host:'127.0.0.1', port:0 }
  if (existsSync(root+'dist/index.html')) server = await preview({ root, preview:bind })
  else {
    server = await createServer({ root, server:{ ...bind, hmr:false } })
    await server.listen()
  }
  base = server.resolvedUrls.local[0]
  browser = await chromium.launch({ headless:true, executablePath:process.env.QD_BROWSER_EXECUTABLE || process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE })
})
after(async () => {
  await browser?.close()
  if (server?.close) await server.close()
  else server?.httpServer.close()
})

const id='123456789', host='access.invalid'
const grant={session_code:'QDI1-'+'3'.repeat(26),signal_token:'session-fixture',invite_role:'view'}
const trust={id:'a'.repeat(64),secret:'QDT1-'+'b'.repeat(64),role:'view',expires_at:'2099-01-01T00:00:00Z'}
async function setup(t, realRemote = false) {
  const context = await browser.newContext({viewport:{width:390,height:844}})
  t.after(() => context.close())
  const page = await context.newPage()
  page.setDefaultTimeout(15000)
  const calls = [], errors=[]
  context.on('page',popup=>popup.on('pageerror',err=>errors.push(err.message)))
  page.on('pageerror',err=>errors.push(err.message))
  await page.addInitScript(() => {
    localStorage.setItem('quickdesk_lang','en-US')
    localStorage.setItem('quickdesk_signaling_url','wss://access.invalid')
  })
  await context.route('**/*', route => {
    const req=route.request()
    const url=new URL(req.url())
    if (url.origin === new URL(base).origin) {
      if (!realRemote && url.pathname === '/remote.html') return route.fulfill({contentType:'text/html',body:'<main>Fixture</main>'})
      return route.continue()
    }
    if (url.hostname !== host) { errors.push(url.hostname); return route.abort() }
    const body=req.postDataJSON()
    const path=url.pathname
    calls.push({path,body, query:url.search, signed:!!req.headers().authorization})
    if (path==='/v1/features') return route.fulfill({ json:{} })
    if (path==='/v1/me') return route.fulfill({ json:{id:7,username:'Owner'} })
    if (path==='/v1/me/devices') return route.fulfill({ json:{items:[{
      device_id:id, device_name:'Verified', online:true, logged_in:true,
    }]}})
    if (path==='/v1/me/favorites' || path==='/v1/me/connections') return route.fulfill({ json:{items:[]} })
    if (path.endsWith('/capabilities')) return route.fulfill({json:{version:2,host_supported:true,online:true,password_set:true,allow_requests:true}})
    if (path.endsWith('/requests')) return route.fulfill({ json:{id:'request',poll_token:'fixture'} })
    if (path.endsWith('/cancel')) return route.fulfill({status:204})
    if (path.endsWith('/poll')) return route.fulfill({json:{...grant,trust,status:'approved'}})
    if (path.endsWith('/connect')) return route.fulfill({json: body.method==='trusted' ?
      {...grant,trust:{...trust,secret:'QDT1-'+'e'.repeat(64)}} : grant})
    return route.fulfill({status:404,json:{}})
  })
  await page.goto(base+'?device='+id+'&code=legacy-fixture#/remote')
  const field=page.getByPlaceholder('Enter access code')
  await field.waitFor()
  assert.equal(await field.inputValue(),'legacy-fixture')
  assert.ok(!page.url().includes('legacy-fixture'))
  await page.getByTestId('access-role').selectOption('view')
  return { page, calls, errors, context, method:page.getByTestId('access-method') }
}

test('secure password, manual approval, cancellation and rotating browser trust share one connection form', async t => {
  const {page,calls,errors,method}=await setup(t)
  async function submit(label='Connect') {
    const pending=page.waitForEvent('popup')
    await page.getByRole('button',{name:label,exact:true}).click()
    const popup=await pending
    await popup.getByText('Fixture').waitFor()
    assert.doesNotMatch(popup.url(), /QDI1|QDT1|session-fixture|password-fixture/)
    const packet=await popup.evaluate(() => {
      const key = new URL(location.href).searchParams.get('ref')
      return JSON.parse(sessionStorage.getItem('quickdesk_remote_handoff__'+key))
    })
    assert.equal(packet.access_code, grant.session_code)
    assert.equal(packet.signal_token, grant.signal_token)
    assert.equal(packet.role,'view')
    await popup.close()
  }
  await method.selectOption('password')
  await page.getByPlaceholder('Security password').fill('password-fixture-123')
  await submit()
  assert.equal(calls.find(c=>c.path.endsWith('/connect')).body.method,'password')
  await method.selectOption('manual')
  await page.getByRole('button',{name:'Send request'}).click()
  await page.getByRole('button',{name:'Cancel'}).click()
  await page.getByRole('button',{name:'Send request'}).waitFor()
  await page.locator('.trust-choice select').selectOption('7')
  await submit('Send request')
  assert.ok(calls.some(c=>c.path.endsWith('/cancel')))
  assert.equal(await method.inputValue(),'trusted')
  const saved = page.locator('.saved-trusts .history-fill')
  await saved.waitFor()
  assert.match(await saved.innerText(), /View only.*2099/)
  await submit()
  await page.evaluate(deviceId => {
    window.postMessage({ type:'quickdesk-connected', deviceId, serverUrl:'wss://access.invalid' }, location.origin)
  }, id)
  await method.selectOption('code')
  await page.locator('.history-list:not(.saved-trusts) .history-fill').click()
  assert.equal(await method.inputValue(),'trusted')
  await submit()
  const uses=calls.filter(c=>c.body?.method==='trusted')
  assert.equal(uses[0].body.trust_secret,trust.secret)
  assert.notEqual(uses[1].body.trust_secret,trust.secret)
  await method.selectOption('manual')
  await page.getByTestId('trust-days').selectOption('30')
  await submit('Send request')
  const requests = calls.filter(c=>c.path.endsWith('/requests'))
  assert.equal(requests.at(-2).body.trust_days, 7)
  assert.equal(requests.at(-2).body.trust_id, undefined)
  assert.equal(requests.at(-1).body.trust_id, trust.id)
  assert.equal(requests.at(-1).body.trust_secret, 'QDT1-'+'e'.repeat(64))
  assert.equal(requests.at(-1).body.trust_days, 30)
  await page.reload()
  await saved.click()
  assert.equal(await method.inputValue(),'trusted')
  assert.equal(await page.getByTestId('access-role').inputValue(),'view')
  await page.getByTestId('access-role').selectOption('control')
  await page.getByRole('button',{name:'Connect',exact:true}).click()
  await page.getByRole('alert').filter({ hasText:'does not cover' }).waitFor()
  assert.equal(calls.filter(c=>c.body?.method==='trusted').length,2)
  await page.getByRole('button',{name:'Forget on this browser'}).click()
  await saved.waitFor({ state:'hidden' })
  assert.doesNotMatch(await page.evaluate(()=>JSON.stringify([localStorage,sessionStorage])),/password-fixture|QDT1-|QDI1-/)
  assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth),false)
  assert.deepEqual(errors,[])
})

test('favorites and the wall reuse scoped trust and never retry a rejected grant with a password', async t => {
  const {page,context,calls,errors,method}=await setup(t)
  await context.routeWebSocket('wss://access.invalid/**',() => {})
  await page.route('**/v1/me/devices?*', route => route.fulfill({ json:{items:[]} }))
  await page.route('**/v1/me/favorites', route => route.fulfill({
    json:{items:[{ device_id:id, device_name:'Shared', access_password:'old-fixture' }]},
  }))
  await page.evaluate(() => {
    localStorage.setItem('quickdesk_user_access_token','fixture')
    localStorage.setItem('quickdesk_user_info','{"id":7,"username":"Owner"}')
  })
  await page.reload()
  await page.getByTestId('access-role').selectOption('view')
  await method.selectOption('manual')
  await page.getByTestId('trust-days').selectOption('7')
  const granted = page.waitForEvent('popup')
  await page.getByRole('button',{name:'Send request'}).click()
  await (await granted).close()
  await page.locator('.nav-items a[href="#/devices"]').click()
  const favorite = page.locator('.device-item').filter({hasText:'Shared'})
  await favorite.getByText('Trusted device').waitFor()
  const opened = page.waitForEvent('popup')
  await favorite.getByRole('button',{name:'View only'}).click()
  await (await opened).close()
  assert.equal(calls.find(c=>c.body?.method==='trusted').body.role,'view')
  const uses = []
  await page.route('**/access/connect', route => {
    uses.push(route.request().postDataJSON())
    return route.fulfill({status:403,json:{code:'TRUST_INVALID'}})
  })
  await page.locator('.nav-items a[href="#/wall"]').click()
  await page.getByTestId('wall-add').click()
  await page.locator('.wall-picker input[value="'+id+'"]').check()
  await page.getByTestId('wall-submit').click()
  await page.getByTestId('wall-start').click()
  await page.locator('[data-state="trustError"]').waitFor()
  assert.equal(await page.getByRole('button',{name:'Enter access code'}).count(),0)
  assert.equal(uses.length,1)
  assert.equal(uses[0].method,'trusted')
  assert.equal(uses[0].role,'view')
  assert.notEqual(uses[0].trust_secret,trust.secret)
  assert.ok(!calls.some(c=>c.path.endsWith('access-code:verify')))
  await page.route('**/v1/me', route => route.fulfill({ json:{id:8, username:'Another'} }))
  await page.evaluate(() => {
    localStorage.setItem('quickdesk_user_info','{"id":8}')
    localStorage.setItem('quickdesk_user_access_token','fixture-new')
  })
  await page.goto(base+'#/remote')
  await page.getByText('Another',{exact:true}).first().waitFor()
  await page.locator('#device-id').fill(id)
  assert.equal(await page.locator('.saved-trusts').count(),0)
  await method.selectOption('trusted')
  await page.getByRole('button',{name:'Connect',exact:true}).click()
  await page.getByRole('alert').filter({hasText:'No saved grant'}).waitFor()
  assert.equal(uses.length,1)
  assert.deepEqual(errors,[])
})

test('connection history stays usable with a keyboard and compact screens, without resending credentials', async t => {
  const {page,errors}=await setup(t)
  const field=page.locator('#device-id')
  await field.press('Enter')
  assert.ok(await page.locator('#secret').evaluate(el=>el===document.activeElement))
  await page.evaluate(()=>{
    window.postMessage({type:'quickdesk-connected',deviceId:'987654321',serverUrl:'wss://access.invalid'},location.origin)
  })
  const fill=page.locator('.history-fill')
  await fill.waitFor()
  for (const width of [320,390,768,1024,1280]) {
    await page.setViewportSize({width,height:824})
    const overflows=await page.evaluate(()=>[...document.querySelectorAll('.content-area,.card,.access-options,.history-item')]
      .filter(el=>el.scrollWidth>el.clientWidth+1).map(el=>el.className))
    assert.deepEqual(overflows,[])
  }
  await fill.press('Enter')
  assert.equal(await field.inputValue(),'987654321')
  assert.equal(await page.locator('#secret').inputValue(),'')
  await page.locator('.icon-btn.danger').press('Enter')
  await fill.waitFor({state:'hidden'})
  assert.deepEqual(errors,[])
})

test('authenticated device list requests only V2 metadata and signs an account proof without reading ordinary codes', async t => {
  const {page,context,calls,errors}=await setup(t)
  const authentication=Promise.withResolvers()
  await context.routeWebSocket('wss://access.invalid/**',socket=>{
    socket.onMessage(raw => authentication.resolve(JSON.parse(raw)))
  })
  await page.evaluate(()=>{
    localStorage.setItem('quickdesk_user_access_token','fixture')
    localStorage.setItem('quickdesk_user_info','{"id":7,"username":"Owner"}')
  })
  await page.reload()
  await page.locator('.nav-items a[href="#/devices"]').click()
  const popup = page.waitForEvent('popup')
  await page.getByRole('button',{name:'View only',exact:true}).click()
  const remote=await popup
  await remote.getByText('Fixture').waitFor()
  assert.equal((await authentication.promise).access_v2,true)
  assert.equal(calls.find(c=>c.path==='/v1/me/devices').query,'?access_v2=1')
  const authorized=calls.find(c=>c.path==='/v1/me/devices/'+id+'/access/connect')
  assert.equal(authorized.signed,true)
  assert.equal(authorized.body.role,'view')
  assert.equal(calls.some(c=>c.path.endsWith('access-code:verify') || c.path.endsWith('/'+id)),false)
  assert.deepEqual(errors,[])
})

test('服务短时故障保留设备列表，确认主机离线后只刷新列表', async t => {
  const { page, context, errors } = await setup(t)
  await context.routeWebSocket('wss://access.invalid/**', () => {})
  await page.evaluate(() => {
    localStorage.setItem('quickdesk_user_access_token', 'fixture')
    localStorage.setItem('quickdesk_user_info', JSON.stringify({ id: 7, username: 'Owner' }))
  })
  await page.reload()
  await page.locator('.nav-items a[href="#/devices"]').click()
  const row = page.locator('.device-item').filter({ hasText: 'Verified' })
  const connect = row.getByRole('button', { name: 'Connect', exact: true })
  await connect.waitFor()
  let queries = 0
  let attempts = 0
  await page.route('**/v1/me/devices?*', route => {
    queries++
    return route.fulfill({ status: 503, json: { code: 'SERVICE_UNAVAILABLE' } })
  })
  await page.route('**/access/capabilities', route => {
    attempts++
    return attempts === 1
      ? route.fulfill({ status: 503, json: { code: 'PRESENCE_UNAVAILABLE' } })
      : route.fulfill({ json: { version: 2, online: false } })
  })
  await connect.click()
  await page.getByText('Cannot check device status right now.', { exact: false }).waitFor()
  await row.locator('.device-status.online').waitFor()
  await page.getByRole('button', { name: /Refresh/ }).click()
  await page.getByRole('status').filter({ hasText: 'last known list' }).waitFor()
  await row.locator('.device-status.online').waitFor()
  const corrected = page.waitForResponse(response => response.url().includes('/v1/me/devices?'))
  await connect.click()
  await row.locator('.device-status.offline').waitFor()
  await corrected
  assert.equal(await connect.count(), 0)
  assert.equal(queries, 2)
  assert.equal(attempts, 2)
  assert.deepEqual(errors, [])
})

test('relay preference survives reload and a cloud session fails closed without TURN', async t => {
  const { page, context, errors } = await setup(t, true)
  await page.goto(base + '#/settings')
  const mode = page.getByLabel('Connection mode')
  assert.equal(await mode.inputValue(), 'all')
  await mode.selectOption('relay')
  await page.reload()
  assert.equal(await mode.inputValue(), 'relay')

  await page.route('**/access-code:verify', route => route.fulfill({ json: { signal_token: 'fixture' } }))
  await context.route('**/v1/ice-config', route => route.fulfill({
    json: { ice_servers: [{ urls: 'stun:ignored.test' }] },
  }))
  await context.routeWebSocket('wss://access.invalid/**', () => errors.push('unexpected signaling connection'))
  await page.goto(base + '?device=' + id + '&code=legacy-fixture#/remote')
  await page.getByTestId('access-role').selectOption('view')
  const opened = page.waitForEvent('popup')
  await page.getByRole('button', { name: 'Connect', exact: true }).click()
  const popup = await opened
  await popup.locator('#connStatus').filter({ hasText: /TURN relay unavailable/ }).waitFor()
  assert.equal(await popup.evaluate(() => !!window.remoteDesktopApp?.session?.pc), false)
  assert.deepEqual(errors, [])
})

test('LAN-only proof and signaling run from the local release bundle without cloud or TURN requests', async t => {
  const {page,calls,errors,method,context}=await setup(t,true)
  await page.evaluate(() => localStorage.setItem('quickdesk_ice_transport_policy', 'relay'))
  const nonce='c'.repeat(32), code='QDL1-'+'a'.repeat(32), client='d'.repeat(32)
  const token='QDL1-'+client+'-'+'f'.repeat(32)
  const handshake=Promise.withResolvers()
  const hosts=[]
  await context.routeWebSocket('ws://127.0.0.1:53211/**',socket=>{
    const path=new URL(socket.url()).pathname
    hosts.push(path)
    if (path==='/v1/lan') {
      socket.onMessage(raw=>{
        const packet=JSON.parse(raw)
        assert.equal(packet.proof,createHmac('sha256',code).update('QD-LAN/1\n'+id+'\n'+nonce).digest('hex'))
        socket.send(JSON.stringify({type:'lan_ready',device_id:id,client_id:'qdl_client_'+client,signal_token:token}))
      })
      socket.send(JSON.stringify({type:'lan_challenge',device_id:id,nonce}))
    } else socket.onMessage(raw=>{
      const packet=JSON.parse(raw)
      if (packet.type==='auth') {
        handshake.resolve(packet)
        socket.send(JSON.stringify({type:'auth_ok'}))
      }
    })
  })
  const target=page.locator('#device-id')
  await target.fill('')
  await target.pressSequentially('192.168.1.200:53211')
  assert.equal(await method.inputValue(),'lan')
  assert.equal(await target.inputValue(),'192.168.1.200:53211')
  assert.ok(await target.evaluate(el=>el===document.activeElement))
  assert.equal(await page.getByPlaceholder('QDL1-…').inputValue(),'')
  await target.fill('123456789')
  await method.selectOption('manual')
  await target.fill('192.0.2.1')
  await page.getByRole('button',{name:'Send request'}).click()
  await page.getByRole('alert').waitFor()
  assert.ok(!calls.some(c=>c.path.includes('192.0.2.1')))
  await target.fill('127.0.0.1')
  assert.equal(await method.inputValue(),'lan')
  assert.equal(hosts.length,0)
  await page.getByPlaceholder('QDL1-…').fill(code)
  const start=calls.length
  const opened=page.waitForEvent('popup')
  await page.getByRole('button',{name:'Connect',exact:true}).click()
  const popup=await opened
  await popup.waitForFunction(()=>window.remoteDesktopApp?.session?.pc != null, undefined, {timeout:15000})
  const auth=await handshake.promise
  assert.equal(auth.client_id,'qdl_client_'+client)
  assert.equal(auth.signal_token,token)
  assert.deepEqual(hosts,['/v1/lan','/v1/realtime/signal'])
  assert.deepEqual(await popup.evaluate(()=>remoteDesktopApp.session.pc.getConfiguration().iceServers),[])
  assert.equal(await popup.evaluate(() => remoteDesktopApp.session.pc.getConfiguration().iceTransportPolicy), 'all')
  assert.equal(calls.length,start)
  assert.doesNotMatch(popup.url(),/QDL1-|signal_token|code=/)
  assert.deepEqual(errors,[])
})

test('local approval requires matching SAS, reconnects with sealed trust, and verifies signed revocation', async t => {
  const {page,calls,errors,method,context}=await setup(t)
  const {open,state}=makeLanFixture()
  await context.routeWebSocket('ws://127.0.0.1:53211/v1/lan',socket=>{
    socket.onMessage(open(data=>socket.send(JSON.stringify(data))))
  })
  await method.selectOption('lan')
  await page.getByPlaceholder('192.168.1.20:53211').fill('127.0.0.1')
  const verify=page.getByTestId('lan-method')
  await verify.selectOption('pair')
  await page.getByTestId('trust-days').selectOption('7')
  const connect=page.getByRole('button',{name:'Connect',exact:true})
  const start=calls.length
  await connect.click()
  const review=page.getByTestId('lan-review')
  await review.waitFor()
  assert.equal(state.sends.length,2)
  assert.equal((await review.locator('strong').textContent()).replace(' ',''), state.derive('sas').slice(0,10).toUpperCase())
  await page.getByRole('button',{name:'Cancel'}).click()
  await connect.waitFor()
  assert.equal(state.sends.length,2)
  await connect.click()
  await review.waitFor()
  async function confirm(button) {
    const pending=page.waitForEvent('popup')
    await button.click()
    const popup=await pending
    await popup.getByText('Fixture').waitFor()
    const packet=await popup.evaluate(() => {
      const key = new URL(location.href).searchParams.get('ref')
      return JSON.parse(sessionStorage.getItem('quickdesk_remote_handoff__'+key))
    })
    assert.equal(packet.role,'view')
    assert.equal(packet.access_code,state.session)
    assert.ok(!JSON.stringify(packet).includes(state.derive('trust')))
    assert.ok(!popup.url().includes(state.session))
    await popup.close()
  }
  await confirm(review.getByRole('button'))
  const initial=state.session
  await verify.selectOption('trusted')
  await confirm(connect)
  assert.notEqual(state.session,initial)
  assert.ok(!state.sends.join('').includes(state.derive('trust')))
  page.once('dialog',dialog=>dialog.accept())
  await page.getByRole('button',{name:'Revoke LAN trust'}).click()
  await page.getByText('LAN trust revoked on both devices.').waitFor()
  await connect.click()
  await page.getByText(/No saved grant/).waitFor()
  assert.equal(calls.length,start)
  assert.deepEqual(errors,[])
})

test('users can reach legacy servers and invitation-aware old hosts, but account denial never retries a code', async t => {
  const {page,context,errors,method}=await setup(t)
  const order=[]
  let capabilities
  await context.routeWebSocket('wss://access.invalid/**',socket=>socket.onMessage(()=>{}))
  await page.route('**/access/capabilities',route=>{
    order.push('capabilities')
    if (capabilities) return route.fulfill({json:capabilities})
    return route.fulfill({status:404,body:'404 page not found'})
  })
  await page.route('**/me/devices/'+id,route=>{
    order.push('legacy')
    return route.fulfill({json:{device_id:id,logged_in:true,access_code:'legacy-client-test'}})
  })
  await page.route('**/access-code:verify',route=>{
    order.push('verify')
    assert.equal(route.request().postDataJSON().code,'legacy-client-test')
    return route.fulfill({json:{signal_token:'old-token'}})
  })
  await page.evaluate(()=>{
    localStorage.setItem('quickdesk_user_access_token','fixture')
    localStorage.setItem('quickdesk_user_info','{"id":7,"username":"Owner"}')
  })
  await page.reload()
  await method.selectOption('account')
  const pending=page.waitForEvent('popup')
  await page.getByRole('button',{name:'Connect',exact:true}).click()
  const popup=await pending
  await popup.getByText('Fixture').waitFor()
  assert.doesNotMatch(popup.url(),/legacy-client-test|old-token/)
  assert.deepEqual(order,['capabilities','legacy','verify'])
  await popup.close()
  capabilities={version:2,online:true,host_supported:true,legacy_account:true,access_code_enabled:true}
  order.length=0
  const legacy=page.waitForEvent('popup')
  await page.getByRole('button',{name:'Connect',exact:true}).click()
  await (await legacy).close()
  assert.deepEqual(order,['capabilities','legacy','verify'])
  capabilities.legacy_account=false
  order.length=0
  await page.route('**/access/connect',route=>{
    order.push('account')
    return route.fulfill({status:403,json:{code:'FORBIDDEN'}})
  })
  await page.getByRole('button',{name:'Connect',exact:true}).click()
  await page.locator('.hint.error').waitFor()
  assert.deepEqual(order,['capabilities','account'])
  assert.deepEqual(errors,[])
})

async function signInForRemote(page, context, onSocket = () => {}) {
  await context.routeWebSocket('wss://access.invalid/**', onSocket)
  await page.evaluate(() => {
    localStorage.setItem('quickdesk_user_access_token', 'fixture')
    localStorage.setItem('quickdesk_user_info', '{"id":7,"username":"Owner"}')
  })
}

test('登录后将我的设备加入屏幕墙，单台、分组与授权失败重试均只取账号票据', async t => {
  const { page, context, calls, errors } = await setup(t)
  await signInForRemote(page, context)
  const second = '987654321'
  const devices = [
    { device_id:id, device_name:'Desk', online:true, logged_in:true },
    { device_id:second, device_name:'Studio', online:true, logged_in:true, access_code:'obsolete' },
    { device_id:'987654320', device_name:'Signed out', online:true, logged_in:false },
    { device_id:'987654322', device_name:'Offline', online:false, logged_in:false },
  ]
  await page.route('**/v1/me/devices?*', route => route.fulfill({json:{items:devices}}))
  await page.route('**/v1/me/favorites', route => route.fulfill({json:{items:[
    { device_id:id, access_password:'old-password' },
  ]}}))
  const proofs = []
  await page.route('**/v1/me/devices/*/access/connect', route => {
    const req = route.request()
    proofs.push([new URL(req.url()).pathname, req.postDataJSON(), !!req.headers().authorization])
    return route.fulfill({status:403, json:{code: proofs.length === 1 ? 'AUTH_INVALID' : 'FORBIDDEN'}})
  })
  await page.goto(base + '#/wall')
  await page.getByTestId('wall-add').click()
  for (const device of devices) {
    const input = page.locator('.wall-picker input[value="' + device.device_id + '"]')
    await input.check()
    if (device.logged_in) assert.match(await input.locator('..').innerText(), /My account/)
  }
  await page.getByTestId('wall-submit').click()
  const tile = page.locator('[data-device="' + id + '"]')
  await page.locator('[data-state="signedOut"]').getByText('Host not signed in').waitFor()
  assert.equal(await page.locator('[data-state="offline"] .preview button, [data-state="signedOut"] .preview button').count(), 0)
  await tile.getByRole('button',{name:'Connect',exact:true}).click()
  await page.locator('[data-state="accountError"]').waitFor()
  assert.deepEqual(proofs, [['/v1/me/devices/' + id + '/access/connect', {role:'control'}, true]])
  await tile.getByRole('button',{name:'Retry',exact:true}).click()
  await page.waitForFunction(() => document.querySelector('[data-state="accountError"]'))
  assert.equal(proofs.length, 2)
  await page.getByTestId('wall-start').click()
  await page.waitForFunction(() => document.querySelectorAll('[data-state="accountError"]').length === 2)
  assert.deepEqual(proofs.map(p => p[0].split('/')[4]).sort(), [id, id, id, second])
  assert.ok(proofs.every(([, body, signed]) => signed && body.role === 'control'))
  assert.equal(await page.locator('dialog input[type="password"]').count(), 0)
  assert.equal(await page.getByText('Enter access code').count(), 0)
  assert.equal(calls.some(c => c.path.endsWith('access-code:verify') || c.path.endsWith('/' + id)), false)
  assert.deepEqual(errors, [])
})

test('remote form suggests account access for a typed ID, history and a link without connecting', async t => {
  const { page, context, calls, errors, method } = await setup(t)
  await signInForRemote(page, context)
  await page.goto(base + '#/remote')
  const field = page.locator('#device-id')
  const waitForAccount = () => page.waitForFunction(
    () => document.querySelector('[data-testid="access-method"]')?.value === 'account',
    null, { timeout: 5000 })
  await field.fill(id)
  await waitForAccount()
  await field.fill('987654321')
  assert.equal(await method.inputValue(), 'code')
  await page.evaluate(deviceId => window.postMessage({
    type: 'quickdesk-connected', deviceId, serverUrl: 'wss://access.invalid',
  }, location.origin), id)
  await page.locator('.history-fill').filter({ hasText: id }).click()
  await waitForAccount()
  const count = await page.evaluate(async deviceId => {
    const received = new Promise(resolve => window.addEventListener('message', resolve, { once: true }))
    window.postMessage({ type: 'quickdesk-connected', deviceId, serverUrl: 'wss://access.invalid', saved: true }, location.origin)
    await received
    return JSON.parse(localStorage.getItem('quickdesk_connection_history')).find(item => item.deviceId === deviceId).connectCount
  }, id)
  assert.equal(count, 1)
  await page.goto(base + '?device=' + id + '#/remote')
  await waitForAccount()
  assert.ok(calls.some(c => c.path === '/v1/me/devices' && c.query === '?access_v2=1'))
  assert.equal(calls.some(c => /access\/|access-code:verify/.test(c.path)), false)
  await page.getByTestId('access-role').selectOption('view')
  const popup = page.waitForEvent('popup')
  await page.getByRole('button', { name: 'Connect', exact: true }).click()
  await (await popup).close()
  assert.ok(calls.some(c => c.path === '/v1/me/devices/' + id + '/access/connect' && c.body.role === 'view'))
  assert.equal(calls.some(c => c.path.endsWith('/access-code:verify')), false)
  assert.deepEqual(errors, [])
})

test('late device metadata preserves an explicit method or typed code and ignores other servers', async t => {
  const { page, context, calls, errors, method } = await setup(t)
  await signInForRemote(page, context)
  const field = page.locator('#device-id')
  for (const choice of ['password', 'code']) {
    const release = Promise.withResolvers()
    const sent = page.waitForRequest('**/v1/me/devices?*')
    await page.route('**/v1/me/devices?*', async route => {
      await release.promise
      await route.fulfill({ json: { items: [{ device_id: id, online: true, logged_in: true }] } })
    }, { times: 1 })
    await page.goto(base + '?device=' + id + '&choice=' + choice + '#/remote')
    if (choice === 'password') await method.selectOption('password')
    else await page.locator('#secret').fill('entered-by-user')
    await sent
    const response = page.waitForResponse(r => r.url().includes('/v1/me/devices?'))
    release.resolve()
    await (await response).finished()
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
    assert.equal(await method.inputValue(), choice)
    if (choice === 'code') assert.equal(await page.locator('#secret').inputValue(), 'entered-by-user')
  }
  await page.goto(base + '?device=' + id + '&server=wss://other.invalid#/remote')
  await page.getByTestId('access-method').locator('option[value="account"]').waitFor({ state: 'attached' })
  assert.equal(await field.inputValue(), id)
  assert.equal(await method.inputValue(), 'code')
  assert.equal(calls.some(c => /access\/|access-code:verify/.test(c.path)), false)
  assert.deepEqual(errors, [])
})

test('owner access takes priority over a saved grant without retrying on refusal', async t => {
  const { page, context, calls, errors, method } = await setup(t)
  await signInForRemote(page, context)
  await page.reload()
  await page.getByTestId('access-role').selectOption('view')
  await method.selectOption('manual')
  await page.getByTestId('trust-days').selectOption('7')
  const grantWindow = page.waitForEvent('popup')
  await page.getByRole('button', { name: 'Send request' }).click()
  await (await grantWindow).close()
  await page.reload()
  const saved = page.locator('.saved-trusts .history-fill')
  await saved.waitFor()
  await page.waitForFunction(() => document.querySelector('[data-testid="access-method"]')?.value === 'account')
  let attempts = 0
  await page.route('**/v1/me/devices/*/access/connect', route => {
    attempts++
    return route.fulfill({ status: 403, json: { code: 'FORBIDDEN' } })
  })
  await page.getByRole('button', { name: 'Connect', exact: true }).click()
  await page.getByRole('alert').waitFor()
  assert.equal(await method.inputValue(), 'account')
  assert.equal(attempts, 1)
  assert.equal(calls.some(c => c.path.endsWith('/access-code:verify') || c.body?.method === 'trusted'), false)
  await saved.click()
  assert.equal(await method.inputValue(), 'trusted')
  await page.evaluate(() => {
    localStorage.removeItem('quickdesk_user_access_token')
    localStorage.removeItem('quickdesk_user_info')
    window.dispatchEvent(new StorageEvent('storage', { key: 'quickdesk_user_info' }))
  })
  await saved.waitFor({ state: 'hidden' })
  assert.equal(await method.inputValue(), 'code')
  assert.equal(await page.locator('#secret').inputValue(), '')
  assert.deepEqual(errors, [])
})

test('only online signed-in targets qualify and explicit selection survives a later snapshot', async t => {
  const { page, context, calls, errors, method } = await setup(t)
  const connected = Promise.withResolvers()
  await signInForRemote(page, context, socket => {
    socket.onMessage(() => {
      socket.send(JSON.stringify({ type: 'auth_ok' }))
      connected.resolve(socket)
    })
  })
  await page.reload()
  const waitFor = value => page.waitForFunction(expected =>
    document.querySelector('[data-testid="access-method"]')?.value === expected, value, { timeout: 5000 })
  await waitFor('account')
  const socket = await connected.promise
  let revision = 0
  function snapshot(online, loggedIn) {
    socket.send(JSON.stringify({ type: 'snapshot', server_rev: ++revision, data: {
      devices: [{ device_id: id, online, logged_in: loggedIn }], favorites: [],
    } }))
  }
  snapshot(true, false)
  await waitFor('code')
  snapshot(true, true)
  await waitFor('account')
  snapshot(false, true)
  await waitFor('code')
  snapshot(true, true)
  await waitFor('account')
  const field = page.locator('#device-id')
  await field.fill('')
  await method.selectOption('password')
  await method.selectOption('code')
  await field.fill(id)
  snapshot(true, true)
  await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
  assert.equal(await method.inputValue(), 'code')
  assert.equal(calls.some(c => /access\/|access-code:verify/.test(c.path)), false)
  assert.deepEqual(errors, [])
})
