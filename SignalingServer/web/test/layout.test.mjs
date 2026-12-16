import test from 'node:test'
import assert from 'node:assert/strict'
import { withAdmin } from './admin-browser.mjs'

test('desktop form columns align, translations work and a narrow screen uses a single column',async()=>{
  await withAdmin(async ({page,visit,errors})=>{
    const positions=()=>page.locator('.config-field').evaluateAll(nodes=>nodes.map(row=>{
      const label=row.querySelector('.field-label').getBoundingClientRect()
      const control=row.querySelector('.field-control').getBoundingClientRect()
      return {label:label.left,field:control.left,below:control.top>=label.bottom}
    }))
    await visit('preset')
    const rows=await positions()
    assert.equal(rows.length,4)
    assert.equal(new Set(rows.map(r=>r.field)).size,1)
    assert.ok(rows.every(r=>r.field>r.label))
    await visit('settings')
    await page.locator('.config-nav button').nth(1).click()
    const network=await positions()
    assert.equal(network.length,4)
    assert.equal(new Set(network.map(r=>r.field)).size,1)
    await page.getByRole('button',{name:'切换语言'}).click()
    await page.getByRole('menuitem',{name:'English'}).click()
    await page.getByText('TURN shared secret',{exact:true}).waitFor()
    await page.setViewportSize({width:390,height:815})
    assert.ok((await positions()).every(r=>r.below && Math.abs(r.label-r.field)<1))
    for(const route of ['home','devices','devices/803205601','settings','preset','webhooks','audit-logs','system-logs','device-groups','users','admin-users']){
      await visit(route)
      assert.ok(await page.locator('main').evaluate(m=>m.scrollWidth<=m.clientWidth+1),route)
    }
    assert.deepEqual(errors,[])
  })
})
