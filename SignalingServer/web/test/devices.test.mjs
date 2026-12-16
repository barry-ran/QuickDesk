import { test } from 'node:test'
import assert from 'node:assert/strict'
import { withAdmin, devices } from './admin-browser.mjs'

test('devices sort, filter, page, return to the list and remove from a specific group', async () => {
  await withAdmin(async ({page, visit, errors, calls})=>{
    await visit('devices')
    const state = page.locator('.device-table .state-label')
    const first = page.locator('.device-name').first()
    await first.waitFor()
    assert.equal(await state.count(),20)
    assert.ok((await state.allTextContents()).every(value=>value==='在线'))
    const button = name=>page.getByRole('button',{name,exact:true})
    const ids = new Set()
    for(let i=0;i<3;i++){
      if(i) {
        await button('下一页').click()
        await page.getByText('第 '+(i+1)+' 页',{exact:false}).first().waitFor()
      }
      for(const id of await page.locator('.device-name').evaluateAll(list=>list.map(a=>a.getAttribute('href')))){
        assert.ok(!ids.has(id))
        ids.add(id)
      }
    }
    assert.equal(ids.size,devices.length)
    await first.click()
    await page.locator('.device-detail-page').waitFor()
    await button('返回').click()
    await page.getByText('第 3 页',{exact:false}).first().waitFor()
    await page.locator('th').filter({hasText:'状态'}).click()
    await page.waitForFunction(()=>document.querySelector('.device-table .state-label')?.textContent==='离线')
    const sorted=await state.allTextContents()
    assert.equal(sorted.filter(s=>s==='离线').length,18)
    assert.deepEqual(sorted.slice(18),['在线','在线'])
    await page.locator('.device-tools .el-radio-button').filter({hasText:'离线'}).click()
    await page.waitForFunction(()=>document.querySelectorAll('.device-name').length===18)
    assert.ok((await state.allTextContents()).every(value=>value==='离线'))
    await page.locator('.el-table__body .el-checkbox').first().click()
    await button('移出分组').click()
    await page.locator('.el-dialog .el-select').click()
    await page.locator('.el-select-dropdown__item:visible').filter({hasText:'华东门店'}).click()
    await page.locator('.el-dialog').getByRole('button',{name:'确定'}).click()
    await page.waitForFunction(()=>!document.querySelector('.selection-bar'))
    const batch=calls.find(call=>call.path==='admin/devices:batch')
    assert.deepEqual(JSON.parse(batch.body),{ids:[devices[0].device_id],op:'remove_group',group_id:7})
    await page.setViewportSize({width:390,height:800})
    await page.locator('.compact-row').first().waitFor()
    assert.equal(await page.locator('.app-main').evaluate(e=>e.scrollWidth<=e.clientWidth+1),true)
    assert.deepEqual(errors,[])
  })
})
