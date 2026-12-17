import test from 'node:test'
import assert from 'node:assert/strict'
import { decodePreset, decodeSettings, encodePreset, settingsPatch, validatePreset, validateSettings, validServer } from '../src/utils/configuration.js'
import { csvCell } from '../src/utils/export.js'

test('partial settings, separate credentials and explicit removal',()=>{
  const base=decodeSettings({site_enabled:true,site_name:'QuickDesk',api_key:'fixture',turn_urls:'turn:a.example\nturn:b.example'})
  const next=structuredClone(base)
  assert.equal(next.api_key,'')
  assert.equal(next.secret_flags.api_key,true)
  next.site_enabled=false
  assert.deepEqual(settingsPatch(next,base),{site_enabled:false})
  next.clear.api_key=true
  assert.deepEqual(settingsPatch(next,base),{site_enabled:false,api_key:''})
  next.turn_urls.push('turn:b.example')
  assert.deepEqual(validateSettings(next,base),['turn_urls','ops.duplicate',2])
  assert.throws(()=>decodeSettings({}))
})
test('validate CIDR and server addresses before submitting',()=>{
  for (const ip of ['192.168.1.2','192.168.1.0/24','::1','2001:db8::/32']) assert.ok(validServer(ip,'admin_ip_whitelist'))
  for (const ip of ['10.1.1.256','10.1.1','::/129','x::1']) assert.ok(!validServer(ip,'admin_ip_whitelist'))
  assert.ok(validServer('turns:relay.example:5349?transport=tcp','turn_urls'))
  assert.ok(validServer('stun:[2001:db8::23]:3478','stun_urls'))
  assert.ok(!validServer('turn:server:65536','turn_urls'))
  assert.ok(!validServer('https://desk.example/path','allowed_origins'))
})
test('TURN alternatives accept mixed delimiters and reject unsupported TLS transports',()=>{
  const routes = ['turn:relay.example:3478?transport=udp', 'turn:relay.example:3478?transport=tcp',
    'turns:[2001:db8::1]:443?transport=tcp', 'turns:backup.example']
  const base=decodeSettings({site_enabled:true,site_name:'QuickDesk',turn_urls:routes.join(',\n')})
  assert.deepEqual(base.turn_urls,routes)
  assert.deepEqual(settingsPatch(structuredClone(base),base),{})
  for (const route of routes) assert.ok(validServer(route,'turn_urls'))
  for (const route of ['turns:relay.example?transport=udp','TURNS:relay.example?TRANSPORT=UDP','turn:host?transport=quic']) {
    assert.ok(!validServer(route,'turn_urls'))
  }
})
test('presets keep additional locales and report errors in hidden tabs',()=>{
  assert.throws(()=>decodePreset({notice:'{invalid',links:'{}'}))
  const form=decodePreset({notice:'{"fr_FR":"maintenir"}',links:'{"zh_CN":[]}'})
  form.links.en_US.push({text:'',url:'https://site.example'})
  assert.deepEqual(validatePreset(form),['links','ops.nameRequired',0,'en_US','text'])
  form.links.en_US[0].text='Read'
  assert.equal(validatePreset(form),null)
  assert.equal(JSON.parse(encodePreset(form).notice).fr_FR,'maintenir')
  form.min_version='a.b'
  assert.equal(validatePreset(form)[0],'min_version')
  assert.equal(csvCell('=5+6'),"'=5+6")
  assert.equal(csvCell('a,\nb'),'"a,\nb"')
})
