import test from 'node:test'
import assert from 'node:assert/strict'
import { withAdmin, preset, defaults, devices, stamp } from './admin-browser.mjs'

test('a changed online cursor requires explicit refresh, status-service failure never appears as offline',async()=>{
  await withAdmin(async ({page,visit,errors})=>{
    let stale=false
    await page.route('**/v1/admin/devices?*',route=>{
      const request=new URL(route.request().url())
      if (request.searchParams.get('cursor')) {
        stale=true
        return route.fulfill({status:409,json:{code:'DEVICE_LIST_CHANGED'}})
      }
      return route.fulfill({json:{items:[devices[stale?2:1]],total:2,next_cursor:'first-page'}})
    })
    await visit('devices')
    await page.getByRole('button',{name:'下一页'}).click()
    await page.getByRole('button',{name:'刷新并返回第一页'}).click()
    await page.getByText(devices[2].device_name,{exact:true}).waitFor()
    await page.route('**/v1/admin/devices/*',route=>route.fulfill({status:503,json:{code:'presence_unavailable'}}))
    await page.locator('.device-name').click()
    await page.getByText('暂时无法读取设备状态',{exact:false}).waitFor()
    assert.equal(await page.locator('.offline').count(),0)
    assert.deepEqual(errors,[])
  })
})

test('read-only policy, validated IP exclusion warning and deliberate secret clearing',async()=>{
  await withAdmin(async ({page,visit,errors})=>{
    const writes=[]
    await page.route('**/v1/admin/preset',route=>route.fulfill({json:{...preset,can_edit:false}}))
    await visit('preset')
    await page.getByText('仅超级管理员可修改').waitFor()
    assert.equal(await page.locator('button').filter({hasText:'保存配置'}).count(),0)
    await page.locator('.el-radio-button').filter({hasText:'English'}).click()
    assert.equal(await page.locator('#config-notice').inputValue(),'Scheduled maintenance')
    await page.route('**/v1/admin/settings*',route=>{
      const original={...defaults,client_ip:'192.0.2.3',api_key:'',secret_flags:{api_key:true},can_edit:true}
      if (route.request().method()==='GET') return route.fulfill({json:original})
      const body=route.request().postDataJSON()
      writes.push(body)
      if (!body.confirm_ip_exclusion) return route.fulfill({status:409,json:{code:'ADMIN_IP_EXCLUDED'}})
      return route.fulfill({json:{...original,...body}})
    })
    await visit('settings')
    await page.getByRole('button',{name:'安全配置'}).click()
    await page.locator('[data-field="api_key"]').getByText('清除').click()
    await page.getByText('添加 IP',{exact:false}).click()
    await page.locator('#config-admin_ip_whitelist').fill('192.168.1.0/24')
    await page.getByRole('button',{name:'保存设置'}).click()
    await page.locator('.el-message-box').getByRole('button',{name:'保存'}).click()
    await page.getByText('当前请求地址 192.0.2.3',{exact:false}).waitFor()
    assert.equal(writes.length,1)
    assert.equal(writes[0].api_key,'')
    assert.equal(writes[0].turn_auth_secret,undefined)
    await page.getByRole('button',{name:'仍要限制此地址'}).click()
    await page.getByText('更改已保存').waitFor()
    assert.equal(writes[1].confirm_ip_exclusion,true)
    assert.deepEqual(errors,[])
  })
})

test('system logs show privilege errors and filter files on small screens',async()=>{
  await withAdmin(async ({page,visit,errors})=>{
    let denied=true
    await page.route('**/v1/admin/system/logs',route=>denied ? route.fulfill({status:403,json:{code:'FORBIDDEN'}})
      : route.fulfill({json:{items:['app','gateway'].map((name,i)=>({name:name+'.log',size_bytes:1024+i,modified_at:stamp}))}}))
    await page.setViewportSize({width:390,height:815})
    await visit('system-logs')
    await page.getByText('仅超级管理员可访问系统日志').waitFor()
    denied=false
    await page.getByRole('button',{name:'重试'}).click()
    await page.getByPlaceholder('搜索日志文件名').fill('gate')
    await page.locator('article').filter({hasText:'gateway.log'}).waitFor()
    assert.equal(await page.locator('article').count(),1)
    assert.match(await page.locator('article').innerText(),/gateway\.log/)
    assert.deepEqual(errors,[])
  })
})
