import test from 'node:test'
import assert from 'node:assert/strict'
import { trustedKey, sealTrust, unsealTrust } from '../src/utils/trustedDevice.js'

test('trusted-device credentials are not plaintext and cannot move to a different account or machine', async () => {
  const name = trustedKey('wss://one.invalid','device',1)
  const data = { id:'test',secret:'never-log-this',role:'view',expires_at:new Date(Date.now()+10000).toISOString() }
  const sealed = await sealTrust(name,data)
  assert.equal(sealed.key.extractable,false)
  assert.ok(!JSON.stringify(sealed).includes(data.secret))
  assert.deepEqual(await unsealTrust(name,sealed),data)
  await assert.rejects(unsealTrust(trustedKey('wss://one.invalid','device',2),sealed))
  await assert.rejects(unsealTrust(trustedKey('wss://one.invalid','unrelated',1),sealed))
})
import { secureEndpoint, accessEndpoint, sessionTicket, accountTicket } from '../src/api/deviceAccess.js'

test('account rejection and network errors never fall back to the ordinary stored password', async t => {
  const api = { getServerUrl: () => 'wss://fixture.invalid', getUserInfo: () => ({ id: 7 }), getToken: () => 'fixture',
    matchesServer: () => true, accountConnect: async () => ({ ok:false, code:'FORBIDDEN' }), fetchMyDevice: assert.fail }
  const network = t.mock.method(globalThis,'fetch', async () => Response.json({version:2,online:true,host_supported:true}))
  await assert.rejects(accountTicket(api,'A','view'), /FORBIDDEN/)
  network.mock.mockImplementation(async () => { throw new Error('offline') })
  await assert.rejects(accountTicket(api,'A','view'), /offline/)
})

test('账号接入和旧服验码保留明确离线与服务异常，缺失状态不可视为离线', async t => {
  const api = {
    getServerUrl: () => 'wss://fixture.invalid', getUserInfo: () => ({ id: 7 }),
    getToken: () => 'fixture', matchesServer: () => true,
    accountConnect: async () => ({ ok: false, code: 'PRESENCE_UNAVAILABLE' }),
    fetchMyDevice: async () => ({ ok: true, data: { device_id: 'A', online: true, logged_in: true, access_code: 'fixture' } }),
    verifyAccessCode: t.mock.fn(async () => ({ ok: false, code: 'HOST_OFFLINE' })),
  }
  const network = t.mock.method(globalThis, 'fetch', async () => Response.json({ version: 2, online: false }))
  await assert.rejects(accountTicket(api, 'A', 'view'), /HOST_OFFLINE/)
  network.mock.mockImplementation(async () => Response.json({ version: 2 }))
  await assert.rejects(accountTicket(api, 'A', 'view'), /PRESENCE_UNAVAILABLE/)
  network.mock.mockImplementation(async () => Response.json({ version: 2, online: true, host_supported: true }))
  await assert.rejects(accountTicket(api, 'A', 'view'), /PRESENCE_UNAVAILABLE/)
  network.mock.mockImplementation(async () => new Response('', { status: 503 }))
  await assert.rejects(accountTicket(api, 'A', 'view'), /SERVICE_UNAVAILABLE/)
  assert.equal(api.verifyAccessCode.mock.callCount(), 0)
  network.mock.mockImplementation(async () => new Response('', { status: 404 }))
  await assert.rejects(accountTicket(api, 'A', 'view'), /HOST_OFFLINE/)
  assert.equal(api.verifyAccessCode.mock.callCount(), 1)
})

test('security passwords require a protected endpoint and explicit capability confirmation', async t => {
  for (const server of ['ws://example.org','wss://user:password@example.org','wss://example.org/?secret=x']) {
    assert.equal(secureEndpoint(server),false)
    assert.throws(() => accessEndpoint(server,'A'))
  }
  assert.ok(secureEndpoint('ws://127.0.0.1'))
  const api = accessEndpoint('wss://example.invalid','A')
  const request = t.mock.method(globalThis,'fetch', async () => Response.json({}, {status:404}))
  await assert.rejects(api.password('fixture','view'), /PASSWORD_UNAVAILABLE/)
  assert.equal(request.mock.callCount(),1)
  assert.equal(request.mock.calls[0].arguments[1].body,undefined)
  assert.throws(() => sessionTicket({ signal_token:'ticket',session_code:'fixture' },'view'))
})

test('ordinary device access requires a missing route or an explicit online legacy host', async t => {
  const api = accessEndpoint('wss://device.invalid','123456789')
  const fetch = t.mock.method(globalThis,'fetch',async () => Response.json({code:'DEVICE_NOT_FOUND'},{status:404}))
  await assert.rejects(api.capabilities(),/DEVICE_NOT_FOUND/)
  const legacy = {version:2,online:true,host_supported:false,legacy_host:true,access_code_enabled:true,legacy_account:true}
  for (const info of [{legacy:true},{...legacy,online:false},{...legacy,access_code_enabled:false},{...legacy,legacy_account:false}]) {
    fetch.mock.mockImplementation(async () => Response.json(info))
    await assert.rejects(api.capabilities())
  }
  for (const status of [404,405,501]) {
    fetch.mock.mockImplementation(async () => new Response('missing',{status}))
    assert.equal((await api.capabilities()).legacy,true)
  }
  fetch.mock.mockImplementation(async () => Response.json(legacy))
  assert.equal((await api.capabilities()).legacy,true)
  fetch.mock.mockImplementation(async () => Response.json({...legacy,host_supported:true,legacy_host:false}))
  assert.equal((await api.capabilities()).legacy,true)
  fetch.mock.mockImplementation(async () => Response.json({version:2,online:true,host_supported:true,legacy:true}))
  assert.equal((await api.capabilities()).legacy,false)
})

test('cancelling approval stops polling and sends the poll secret only in the cancellation body', async t => {
  const ctl = new AbortController()
  const api = accessEndpoint('wss://host.invalid','device')
  const calls = []
  t.mock.method(globalThis, 'fetch', async (url, init) => {
    calls.push([url,init])
    if (url.endsWith('capabilities')) return Response.json({version:2,online:true,host_supported:true,allow_requests:true})
    if (url.endsWith('requests')) return Response.json({id:'a',poll_token:'private'})
    return new Response(null, {status:204})
  })
  await assert.rejects(api.manual({role:'view',name:'Tester'},ctl.signal, () => ctl.abort()))
  assert.equal(calls.length,3)
  assert.equal(calls[2][0],'https://host.invalid/v1/devices/device/access/requests/a/cancel')
  assert.deepEqual(JSON.parse(calls[2][1].body),{poll_token:'private'})
})
