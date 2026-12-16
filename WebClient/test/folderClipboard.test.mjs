import test from 'node:test'
import assert from 'node:assert/strict'
import { archiveFolder } from '../js/files/folder-archive.js'
import { pngParts, PngAssembly } from '../js/input/png-clipboard.js'
test('folder ZIP preserves relative names and rejects traversal and links', async () => {
  const entry = {name:'file.txt',isFile:true,file:cb=>cb(new File(['123456789'],'file.txt'))}
  const dir = {name:'project',isDirectory:true,createReader(){
    let batch = [entry]
    return {readEntries(cb) {cb(batch);batch=[]}}
  }}
  const file = await archiveFolder(dir)
  const bytes = new Uint8Array(await file.arrayBuffer())
  assert.equal(file.name,'project.zip')
  assert.match(new TextDecoder().decode(bytes), /project\/file.txt/)
  assert.equal(new DataView(bytes.buffer).getUint32(30 + 8 + 14, true),0xcbf43926)
  for (const name of ['..', '/bad', 'C:bad', 'bad\\child', 'unsafe.']) {
    entry.name=name
    await assert.rejects(archiveFolder(dir))
  }
  entry.name='link'
  entry.isSymbolicLink=true
  await assert.rejects(archiveFolder(dir))
})
test('ordered PNG parts, sizes and missing fragment rejection', () => {
  const data = new Uint8Array(150000)
  data.set([137,80,78,71,13,10,26,10])
  const packets = pngParts(data)
  assert.equal(packets[0].mimeType,'image/png;qd-part=1/4')
  const receiver = new PngAssembly()
  assert.equal(receiver.push(packets[0]),null)
  assert.equal(receiver.push(packets[2]),null)
  assert.equal(receiver.push(packets[3]),null)
  assert.deepEqual(packets.map(p=>receiver.push(p)).at(-1),data)
  assert.deepEqual(pngParts(new Uint8Array(5*1024*1024)),[])
})
