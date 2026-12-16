import assert from 'node:assert/strict'
import { createECDH, createHash, createHmac, randomBytes } from 'node:crypto'

const id = '123456789'
const hash = value => createHash('sha256').update(value).digest()
const mac = (key, value) => createHmac('sha256',key).update(value).digest()
const random = () => randomBytes(16).toString('hex')

// OpenSSL-backed peer shared by Node and the local browser harness.
export function makeLanFixture({badProof=false, approved=true}={}) {
  const state = { sends:[] }
  function open(reply) {
    const host = createECDH('prime256v1')
    const pub = host.generateKeys('hex','uncompressed')
    const nonce = random(), remote = random(), client = random()
    const token = 'QDL1-'+client+'-'+random()
    reply({type:'lan_challenge',device_id:id,nonce,approval:approved})
    function ready(derive) {
      const {role, days} = state.request
      const expiry = state.expires + (state.extend ? 3600 : 0)
      state.session = 'QDL1-'+derive('session').slice(0,32)
      reply({type:'lan_ready',device_id:id,role,days,expires_at:expiry,trust_id:state.trustId,
        signal_token:token,client_id:'qdl_client_'+client,proof:derive('approved/'+expiry+'/'+token)})
    }
    return raw => {
      state.sends.push(raw)
      const msg=JSON.parse(raw)
      if (msg.type === 'lan_pair') {
        state.request = msg
        reply({type:'lan_pair_key',nonce:remote,public_key:pub})
      } else if (msg.type === 'lan_reveal') {
        const request = state.request
        const pre = ['QD-LAN-PAIR/1',id,nonce,request.public_key,msg.nonce,request.role,request.days].join('\n')
        assert.equal(request.commit,hash(pre).toString('hex'))
        const transcript = [pre,pub,remote].join('\n')
        const secret = host.computeSecret(request.public_key,'hex')
        const prk = mac(hash(transcript),secret)
        state.derive = label => mac(prk,label+'\n'+transcript+'\x01').toString('hex')
        assert.equal(msg.proof,state.derive('client'))
        reply({type:'lan_review',proof:badProof ? '0'.repeat(64) : state.derive('host')})
      } else if (msg.type === 'lan_confirm') {
        assert.equal(msg.proof,state.derive('confirm'))
        const days=state.request.days
        state.expires=days ? Math.floor(Date.now()/1000)+days*86400 : 0
        state.trustId=days ? state.derive('id').slice(0,32) : ''
        ready(state.derive)
      } else {
        assert.equal(msg.trust_id,state.trustId)
        assert.equal(msg.role,state.request.role)
        const transcript = ['QD-LAN-TRUST/1',id,nonce,msg.trust_id,msg.nonce,msg.role].join('\n')
        const key = Buffer.from(state.derive('trust'),'hex')
        const derive = label => mac(key,label+'\n'+transcript).toString('hex')
        if (msg.type === 'lan_forget') {
          assert.equal(msg.proof,derive('forget'))
          reply({type:'lan_forgotten',proof:state.badReceipt ? 'a'.repeat(64) : derive('forgotten')})
        } else {
          assert.equal(msg.type,'lan_trust')
          assert.equal(msg.proof,derive('client'))
          ready(derive)
        }
      }
    }
  }
  return {open,state}
}
