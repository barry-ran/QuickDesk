import { test } from 'node:test'
import assert from 'node:assert/strict'
import { withAdmin } from './admin-browser.mjs'

test('login and navigation stay scoped to admin, including a consumed TOTP challenge', async () => {
  await withAdmin(async ({page, visit, errors,origin})=>{
    await page.goto(origin+'/admin/#/login')
    await page.evaluate(()=>{
      localStorage.setItem('other-app', 'unchanged')
      sessionStorage.setItem('other-tab-data','unchanged')
    })
    await page.getByText('清除本机后台登录信息').click()
    assert.deepEqual(await page.evaluate(()=>[localStorage.getItem('other-app'),sessionStorage.getItem('other-tab-data'),localStorage.getItem('quickdesk_admin_access_token')]),['unchanged','unchanged',null])
    const requests=[]
    await page.route('**/v1/admin/auth/sessions*',async route=>{
      requests.push(route.request().postDataJSON())
      if(requests.length===1) return route.fulfill({status:401,json:{code:'TOTP_REQUIRED',pre_token:'test-once'}})
      if(requests.length===2) return route.fulfill({status:401,json:{code:'INVALID_CREDENTIALS'}})
      return route.fulfill({json:{access_token:'fake',admin:{id:9,username:'operator',role:'super_admin'}}})
    })
    await page.locator('[name="username"]').fill('operator')
    await page.locator('[name="password"]').fill('fixture')
    await page.locator('[type="submit"]').click()
    const code=page.locator('[autocomplete="one-time-code"]')
    await code.fill('123456')
    await code.press('Enter')
    await page.locator('.el-alert--error').waitFor()
    await code.fill('111111')
    await code.press('Enter')
    await page.waitForURL('**/#/home')
    assert.equal(requests[1].pre_token,'test-once')
    assert.equal(requests[2].totp_code,'111111')
    assert.equal(requests[2].pre_token,undefined)
    await page.setViewportSize({width:390,height:750})
    await page.getByRole('button',{name:'展开导航'}).click()
    await page.getByRole('link',{name:'预设管理'}).click()
    await page.waitForURL('**/#/preset')
    assert.equal(await page.locator('.nav-open').count(),0)
    assert.deepEqual(errors,[])
  })
})
