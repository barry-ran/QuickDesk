// The host owns authorization and disconnect locking. Local gates close before
// downgrading. Never start input on a negotiated host until it confirms.
export const roleType = 'qd-session-role'
export class SessionRole {
  constructor(initial, send, changed = () => {}, strict = false) {
    this.wanted = initial
    this.send = send
    this.changed = changed
    this.strict = strict
    this.active = ''
    this.supported = null
  }
  get capabilities() { return roleType + ' qd-role-' + this.wanted }
  get canControl() { return this.active === 'control' }
  get canTransfer() { return this.canControl || this.active === 'file' }
  discover(caps) {
    if (this.supported !== null) return
    this.supported = caps.split(/\s+/).includes(roleType)
    if (!this.supported) this.finish(this.strict ? 'denied' : this.wanted)
    else if (!this.active) this.wait()
  }
  wait() {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.finish('denied'), 6000)
  }
  accept(message) {
    if (message?.type !== roleType || this.closed) return false
    if (message.data === 'denied' || message.data === this.wanted) {
      this.supported = true
      this.finish(message.data)
    }
    return true
  }
  finish(role) {
    clearTimeout(this.timer)
    this.active = role
    this.pending?.(role === this.wanted)
    this.pending = null
    this.changed(role)
  }
  async request(role) {
    if (this.closed || this.strict || this.supported === null || !['preview','control','view','file'].includes(role)) return false
    if (this.wanted === role && this.active === role) return true
    this.pending?.(false)
    this.wanted = role
    if (!this.supported) {
      this.finish(role)
      return true
    }
    this.active = ''
    this.changed('')
    return new Promise(resolve => {
      this.pending = resolve
      this.wait()
      try { this.send(roleType, role) } catch { this.finish('denied') }
    })
  }
  close() {
    this.closed = true
    this.finish('')
  }
}
