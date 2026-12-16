import test from 'node:test'
import assert from 'node:assert/strict'
import { withAdmin, defaults, preset } from './admin-browser.mjs'

test('settings fields align, preserve secrets, send a patch and guard stale documents',async()=>{
  await withAdmin(async ({page,visit,calls,errors})=>{
    const saved=[]
    await page.route('**/v1/admin/settings*',async route=>{
      if (route.request().method()==='GET') return route.fulfill({json:defaults})
      const data=route.request().postDataJSON()
      saved.push(data)
      if(saved.length>1) return route.fulfill({status:409,json:{code:'CONFIG_CHANGED'}})
      return route.fulfill({json:{...defaults,...data}})
    })
    await visit('settings')
    const button=name=>page.getByRole('button',{name,exact:true})
    await button('连接与中继').click()
    const xs=await page.locator('.field-control').evaluateAll(nodes=>nodes.map(n=>n.getBoundingClientRect().left))
    assert.equal(xs.length,4)
    assert.equal(new Set(xs).size,1)
    assert.equal(await page.locator('#config-turn_auth_secret').inputValue(),'')
    await button('基础配置').click()
    await page.locator('#config-site_name').fill('Operations')
    await button('保存设置').click()
    await page.locator('.nav-brand strong').filter({hasText:'Operations'}).waitFor()
    assert.deepEqual(saved[0],{site_name:'Operations',expected_updated_at:defaults.updated_at})
    await page.locator('#config-site_name').fill('Draft')
    await button('保存设置').click()
    await page.getByText('配置已被其他人更新',{exact:false}).waitFor()
    assert.equal(await page.locator('#config-site_name').inputValue(),'Draft')
    await page.getByRole('link',{name:'监控面板'}).click()
    await button('继续编辑').click()
    assert.equal(await page.locator('#config-site_name').inputValue(),'Draft')
    assert.deepEqual(errors,[])
  })
})

test('both preset languages, input validation and version confirmation',async()=>{
  await withAdmin(async ({page,visit,errors})=>{
    const saved=[]
    await page.route('**/v1/admin/preset',route=>{
      if(route.request().method()==='GET') return route.fulfill({json:preset})
      saved.push(route.request().postDataJSON())
      return route.fulfill({json:{...preset,...saved.at(-1)}})
    })
    await visit('preset')
    const btn=name=>page.getByRole('button',{name,exact:true})
    await page.locator('#config-notice').fill('<img src="x" onerror="alert(1)">维护提醒')
    assert.equal(await page.locator('.notice-preview img').count(),0)
    await page.locator('.el-radio-button').filter({hasText:'English'}).click()
    await btn('添加链接').click()
    await page.locator('.el-radio-button').filter({hasText:'简体中文'}).click()
    await btn('保存配置').click()
    await page.locator('.field-error').waitFor()
    assert.equal(await page.locator('.editor-line').count(),1)
    await page.locator('.editor-line input').nth(1).fill('Help')
    await page.locator('.editor-line input').nth(2).fill('https://desk.example.com')
    await page.locator('#config-min_version').fill('4.3.0')
    await btn('保存配置').click()
    await page.locator('.el-message-box').getByRole('button',{name:'取消'}).click()
    assert.equal(saved.length,0)
    await btn('保存配置').click()
    await page.locator('.el-message-box').getByRole('button',{name:'保存'}).click()
    await page.getByText('更改已保存').waitFor()
    assert.equal(saved.length,1)
    assert.equal(JSON.parse(saved[0].links).en_US[0].text,'Help')
    assert.equal(JSON.parse(saved[0].links).zh_CN.length,2)
    assert.equal(JSON.parse(saved[0].notice).other,'keep')
    assert.deepEqual(errors,[])
  })
})

test('failed settings load never enables saving a default form',async()=>{
  await withAdmin(async ({page,visit})=>{
    await page.route('**/v1/admin/settings*',r=>r.fulfill({status:503,json:{detail:'offline'}}))
    await visit('settings')
    await page.getByText('offline').waitFor()
    assert.ok(await page.getByRole('button',{name:'保存设置'}).isDisabled())
    assert.equal(await page.locator('#config-site_name').count(),0)
  })
})
