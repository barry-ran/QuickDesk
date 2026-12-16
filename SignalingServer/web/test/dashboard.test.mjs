import test from 'node:test'
import assert from 'node:assert/strict'
import { withAdmin } from './admin-browser.mjs'

test('summary, API drill-down, UTC trends and incident navigation',async()=>{
  await withAdmin(async ({page,visit,calls,errors})=>{
    await visit('home')
    const panel=page.getByTestId('api-health')
    await panel.getByText('接口明细').waitFor()
    assert.equal(calls.find(c=>c.path==='admin/connections').params.summary,'1')
    assert.equal(await panel.locator('.bar-zone').count(),10)
    assert.equal(await panel.locator('.fault').count(),1)
    assert.doesNotMatch(await panel.innerText(),/73,?413/)
    await panel.getByText('接口明细').click()
    await page.locator('.el-dialog code').first().waitFor()
    assert.match(await page.locator('.el-dialog code').first().innerText(),/access\/connect/)
    await page.keyboard.press('Escape')
    assert.equal(calls.filter(c=>c.path==='admin/recordings:storage').length,0)
    await page.getByRole('button',{name:'实例资源'}).click()
    await page.getByText('22.3%').waitFor()
    await page.getByText('30 天',{exact:true}).waitFor()
    await page.keyboard.press('Escape')
    await page.locator('.trend-panel .el-radio-button').filter({hasText:'7d'}).click()
    await page.locator('.filter-bar .el-radio-button').filter({hasText:'最近7天'}).click()
    await page.getByTestId('activity-status').click()
    await page.locator('.el-select-dropdown__item:visible').filter({hasText:'超时'}).click()
    await page.locator('.filter-bar input[inputmode=numeric]').fill('8032')
    const changed=page.waitForResponse(request=>request.url().includes('device_id=8032'))
    await page.locator('.filter-bar input[inputmode=numeric]').press('Enter')
    await changed
    const query=calls.filter(c=>c.path==='admin/activity').at(-1).params
    assert.deepEqual(query,{date_range:'7days',status:'timeout',device_id:'8032',limit:'10'})
    assert.equal(calls.filter(c=>c.path==='admin/trends').at(-1).params.range,'7d')
    await page.locator('.kpi.amber').click()
    await page.locator('.device-name').first().waitFor()
    assert.equal(calls.filter(c=>c.path==='admin/devices').at(-1).params.online,'false')
    assert.deepEqual(errors,[])
  })
})

test('failed presence is not zero devices and older metrics do not look healthy',async()=>{
  await withAdmin(async ({page,visit})=>{
    await page.route('**/v1/admin/stats',r=>r.fulfill({status:503,json:{code:'PRESENCE_UNAVAILABLE'}}))
    await page.route('**/v1/admin/connections*',r=>r.fulfill({json:{api_requests_today:999}}))
    await visit('home')
    await page.locator('.home-page .el-alert').first().waitFor()
    assert.equal(await page.locator('.kpi.green b').innerText(),'—')
    assert.match(await page.getByTestId('api-health').innerText(),/升级信令服务/)
  })
})
