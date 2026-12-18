import { computed, onScopeDispose, reactive, ref, shallowReactive, shallowRef, watch } from 'vue'
import { linkHealth, videoTargets, nextBudget } from './wallQuality.js'
import { startWallPreview } from './wallPreview.js'

const MAX_CONNECTING = 4
const FIRST_FRAME_TIMEOUT = 15_000

export function useWallSessions(catalog, members, scope, view = {}) {
  // Keep native MediaStream objects unproxied. The job itself identifies an
  // attempt, including when the same device is stopped and restarted in a tick.
  const jobs = shallowReactive(new Map())
  const failures = shallowReactive(new Map())
  const eligible = computed(() => {
    const devices = new Map()
    for (const id of members.value) {
      const row = catalog.value.get(id)
      if (!row || row.offline) continue
      devices.set(id, row)
    }
    return devices
  })
  let disposed = false
  const quality = reactive({ fps: 0, mbps: 20, measured: -1, budget: 20, adaptive: true })
  watch(() => [quality.mbps, quality.adaptive], () => { quality.budget = quality.mbps }, { flush: 'sync' })
  const hidden = ref(!!globalThis.document?.hidden)
  const pixelRatio = ref(globalThis.devicePixelRatio || 1)
  const bounds = shallowRef(view.sizes?.value)
  // Coalesce only a burst of splitter/resize events. Pause, resume, monitor
  // selection and document visibility never wait behind this timer.
  if (view.sizes) watch(view.sizes, (next, old, clean) => {
    if (Object.keys(next).some(id => !old?.[id]?.width && next[id].width)) {
      bounds.value = next
      return
    }
    const timer = setTimeout(() => { bounds.value = next }, 130)
    clean(() => clearTimeout(timer))
  })
  const group = ref({ ids: [], source: '' })
  const clock = ref(Date.now())
  function setControlTargets(ids, source) { group.value = { ids: [...ids], source } }
  async function acquireControl(ids) {
    const current = ids.map(id => jobs.get(id))
    if (!ids.length || ids.some(id => !endpoint(id))) return false
    const results = await Promise.all(current.map(job => job.stop.requestRole?.('control') ?? true))
    const ok = results.every(Boolean) && ids.every((id, i) => jobs.get(id) === current[i] && endpoint(id))
    if (!ok) for (const job of current) job.stop.requestRole?.('preview')
    return ok
  }
  function releaseControl(ids) {
    for (const id of ids) jobs.get(id)?.stop?.requestRole?.('preview')
  }
  function ageSeconds(id) {
    const job = jobs.get(id)
    return job?.lastFrame && job.visible !== false ? Math.max(0, Math.floor((clock.value - job.lastFrame) / 1000)) : -1
  }
  function health(id) { return linkHealth(jobs.get(id), clock.value) }
  function iceLost(id) { return ['unstable', 'unresponsive', 'stalled'].includes(health(id)) }
  function displays(id) { return jobs.get(id)?.displays || [] }
  function receipt(id) { return jobs.get(id)?.receipt || 'legacy' }
  function recovering(id) {
    const job = jobs.get(id)
    return !!job?.waitingFresh && job.visible !== false
  }
  function retryFrame(id) {
    const job = jobs.get(id)
    if (!job || job.visible === false) return
    if (job.stop?.refresh?.()) {
      job.resumed = Date.now()
      job.waitingFresh = true
    } else if (canPreview(eligible.value.get(id))) {
      remove(id)
      start(id)
    } else {
      const device = eligible.value.get(id)
      fail(id, job, device?.account ? 'accountError' : device?.trust ? 'trustError' : 'auth')
    }
  }
  function freshTimeout(id) {
    return recovering(id) && clock.value - jobs.get(id).resumed > 8000
  }
  function display(id) { return jobs.get(id)?.display || '' }
  function cursor(id) { return jobs.get(id)?.cursor || null }
  function selectDisplay(id, selected) {
    const job = jobs.get(id)
    if (!job || selected === job.display || !job.displays?.some(row => row.mediaStreamId === selected)) return
    job.endpoint = null
    job.stop.selectDisplay(selected)
  }
  function details(id) {
    const job = jobs.get(id)
    if (!job) return null
    return {
      ...job.plan, extended: !!job.extended,
      rtt: job.rtt ?? job.stats?.rtt,
      measured: job.measured, age: ageSeconds(id),
    }
  }
  function endpoint(id) {
    const job = jobs.get(id)
    const device = eligible.value.get(id)
    if (!device || device.unknown || (device.trust && device.trust.role !== 'control')) return null
    return job?.status === 'live' && !hidden.value && !recovering(id) && !iceLost(id) ? job.endpoint || null : null
  }
  const plans = computed(() => {
    const targets = [...jobs].filter(([, job]) => job.status !== 'queued').map(([id, job]) => ({
      id, ready: job.status === 'live',
      visible: !hidden.value && (!view.visibleIds || view.visibleIds.value.includes(id) || group.value.ids.includes(id)),
      focus: (group.value.source || view.focusId?.value) === id,
      pinned: view.pinnedIds?.value?.includes(id), secondary: view.secondaryIds?.value?.includes(id),
      size: group.value.source === id ? { width: 1024, height: 720 } : bounds.value?.[id],
    }))
    return videoTargets(targets, { fps: quality.fps, mbps: quality.budget, pixelRatio: pixelRatio.value, hidden: hidden.value })
  })
  function applyPlans() {
    for (const plan of plans.value) {
      const job = jobs.get(plan.id)
      if (!job) continue
      if (job.visible === false && plan.enable) {
        job.resumed = Date.now()
        job.waitingFresh = job.status === 'live'
        job.stats = null
        job.undecodedSince = job.lastCheck = job.lastHeartbeat = 0
      }
      job.visible = plan.enable
      job.plan = plan
      job.stop?.setQuality?.(plan)
    }
  }
  // Avoid depending on throttled browser timers for any pause or resume.
  // Vue batches layout/visibility changes within an event loop turn.
  watch(plans, applyPlans)
  function armFirstFrame(id, job) {
    clearTimeout(job.timer)
    if (!hidden.value) job.timer = setTimeout(() => fail(id, job, 'timeout'), FIRST_FRAME_TIMEOUT)
  }
  function visibility(event) {
    const next = event?.type === 'freeze' || (event?.type === 'pagehide' && event.persisted) || !!globalThis.document?.hidden
    if (event?.type === 'pagehide' && !event.persisted) return stopAll()
    hidden.value = next
    bounds.value = view.sizes?.value
    clock.value = Date.now()
    for (const [id, job] of jobs) if (job.status === 'waiting') armFirstFrame(id, job)
    applyPlans()
    if (!next) pump()
  }
  function pixelScaleChanged() { pixelRatio.value = globalThis.devicePixelRatio || 1 }
  const documentEvents = ['visibilitychange', 'freeze', 'resume']
  const windowEvents = ['pagehide', 'pageshow']
  for (const type of documentEvents) globalThis.document?.addEventListener(type, visibility)
  for (const type of windowEvents) globalThis.window?.addEventListener(type, visibility)
  globalThis.window?.addEventListener('resize', pixelScaleChanged)
  let statsTimer, sampling = false
  async function sample() {
    clock.value = Date.now()
    if (sampling || hidden.value) return
    sampling = true
    let bps = 0, samples = 0
    try {
      await Promise.all([...jobs].map(async ([id, job]) => {
        if (job.status !== 'live') return
        if (job.presentation?.lastAt > job.lastFrame) {
          job.lastFrame = job.presentation.lastAt
          if (job.lastFrame > job.resumed) job.waitingFresh = false
          job.undecodedSince = 0
        }
        if (!job.stop?.videoStats) return
        const source = job.stream
        try {
          const stats = await job.stop.videoStats()
          if (jobs.get(id) !== job || job.stream !== source || hidden.value || !stats) return
          const at = Date.now()
          if (job.stats && at > job.stats.at) {
            job.measured = Math.max(0, stats.bytes - job.stats.bytes) * 8000 / (at - job.stats.at)
            bps += job.measured
            if (stats.frames > job.stats.frames) {
              job.lastFrame = at
              if (at > job.resumed) job.waitingFresh = false
              job.undecodedSince = 0
            } else if (stats.selectedBytes > job.stats.selectedBytes) {
              if (!job.undecodedSince || at - job.lastPayload > 4000) job.undecodedSince = at
              job.lastPayload = at
            }
            if (stats.responses > job.stats.responses) job.lastHeartbeat = at
            if (stats.checks > job.stats.checks) job.lastCheck = at
            samples++
          }
          job.stats = { ...stats, at }
        } catch { /* receiver closed during sampling */ }
      }))
      quality.measured = samples ? bps / 1e6 : -1
      if (quality.adaptive && !hidden.value) {
        const visible = [...jobs.values()].filter(job => job.visible && job.status === 'live')
        const slow = visible.filter(job => (job.rtt ?? job.stats?.rtt) > 250 || job.lost)
        quality.budget = nextBudget(quality.mbps, quality.budget, quality.measured,
          visible.length > 0 && slow.length * 3 >= visible.length)
      }
    } finally { sampling = false }
  }
  watch(() => jobs.size > 0, running => {
    clearInterval(statsTimer)
    quality.measured = -1
    quality.budget = quality.mbps
    if (running) statsTimer = setInterval(sample, 1000)
  })

  function canPreview(device) {
    if (!device || device.unknown) return false
    if (device.account) return true
    if (device.trust) return ['control', 'view'].includes(device.trust.role)
    return !!device.accessCode
  }

  function state(id) {
    const device = catalog.value.get(id)
    if (!scope.value || !device) return 'unavailable'
    if (device.unknown && !jobs.has(id)) return 'unknown'
    if (device.signedOut) return 'signedOut'
    if (device.offline) return 'offline'
    if (jobs.has(id)) return jobs.get(id).status
    if (failures.has(id)) return failures.get(id)
    if (canPreview(device)) return 'idle'
    return device.trust ? 'noPreview' : 'auth'
  }

  function stream(id) {
    return jobs.get(id)?.stream || null
  }

  function remove(id) {
    failures.delete(id)
    const job = jobs.get(id)
    if (!job) return
    jobs.delete(id)
    clearTimeout(job.timer)
    job.cancelFrame?.()
    job.stop?.()
  }

  function fail(id, job, reason) {
    if (jobs.get(id) !== job) return
    remove(id)
    failures.set(id, reason)
    pump()
  }

  function pump() {
    if (disposed || hidden.value) return
    // Waiting for decoded video still consumes a connection slot. Only a
    // confirmed frame, cancellation or failure lets the next device start.
    let available = MAX_CONNECTING
    for (const job of jobs.values()) {
      if (job.status === 'connecting' || job.status === 'waiting') available--
    }
    for (const [id, job] of jobs) {
      if (available <= 0) break
      if (job.status !== 'queued') continue
      const device = eligible.value.get(id)
      if (!device || device.unknown || (!job.manualCode && !canPreview(device))) {
        remove(id)
        continue
      }
      available--
      job.status = 'connecting'
      job.stop = startWallPreview({
        deviceId: id,
        account: device.account,
        trust: device.trust,
        accessCode: device.account || device.trust ? '' : job.manualCode || device.accessCode,
        onEndpoint(value) { if (jobs.get(id) === job) job.endpoint = value },
        onCursor(value) { if (jobs.get(id) === job) job.cursor = value },
        onSync(value) { if (jobs.get(id) === job) job.receipt = value },
        onLink(lost) { if (jobs.get(id) === job) job.lost = lost },
        onDisplays(displays, selected, extended) {
          if (jobs.get(id) !== job) return
          job.displays = displays
          job.display = selected
          job.extended = extended
        },
        onHeartbeat(type, rtt) {
          if (jobs.get(id) !== job) return
          if (type === 'pong') {
            job.pong = Date.now()
            job.rtt = rtt
          } else {
            job.pinging = type === 'begin' ? Date.now() : 0
            job.pong = 0
            job.rtt = null
          }
        },
        onStream(source) {
          if (jobs.get(id) !== job) return
          job.cancelFrame?.()
          job.presentation = null
          job.stats = null
          job.lastFrame = job.undecodedSince = 0
          armFirstFrame(id, job)
          job.status = 'waiting'
          job.stream = source
        },
        onError: reason => fail(id, job, reason),
      })
      job.manualCode = ''
    }
  }

  function start(id, manualCode = '') {
    const device = eligible.value.get(id)
    if (disposed || !scope.value || !device || device.unknown || jobs.has(id)) return true
    if (manualCode && (device.account || device.trust)) return false
    if (!manualCode && (!canPreview(device) || state(id) === 'auth')) return true
    failures.delete(id)
    jobs.set(id, shallowReactive({ status: 'queued', stream: null, manualCode }))
    pump()
    return true
  }

  function stop(id) {
    remove(id)
    pump()
  }

  function stopMany(ids) {
    for (const id of ids) remove(id)
    pump()
  }

  function stopAll() {
    setControlTargets([], '')
    // Do not advance the queue during bulk cancellation.
    for (const id of jobs.keys()) remove(id)
    failures.clear()
  }

  function firstFrame(id, source, element) {
    const job = jobs.get(id)
    if (!source || job?.stream !== source || job.status !== 'waiting') return
    clearTimeout(job.timer)
    job.lastFrame = Date.now()
    job.waitingFresh = false
    if (element?.requestVideoFrameCallback) {
      // Prefer presentation times, with WebRTC decoder stats as a fallback
      // for hidden elements and browsers without video frame callbacks.
      // A plain object avoids re-rendering the entire wall for each frame.
      const presentation = job.presentation = { lastAt: job.lastFrame }
      const frame = () => {
        if (jobs.get(id) !== job || element.srcObject !== source) return
        presentation.lastAt = Date.now()
        if (job.waitingFresh && presentation.lastAt > job.resumed) job.waitingFresh = false
        handle = element.requestVideoFrameCallback(frame)
      }
      let handle = element.requestVideoFrameCallback(frame)
      job.cancelFrame = () => element.cancelVideoFrameCallback?.(handle)
    }
    job.status = 'live'
    pump()
  }

  function mediaError(id, source) {
    const job = jobs.get(id)
    if (source && job?.stream === source) fail(id, job, 'failed')
  }

  watch([scope, eligible], ([key, devices], [previousKey, previous]) => {
    if (!key || key !== previousKey) return stopAll()
    for (const id of [...jobs.keys(), ...failures.keys()]) {
      const before = previous.get(id)
      const after = devices.get(id)
      if (!after) {
        remove(id)
        continue
      }
      if (before?.account !== after.account || before?.trust?.role !== after.trust?.role ||
          before?.accessCode !== after.accessCode) {
        // An already queued or pending attempt cannot change credentials.
        if (jobs.has(id) && jobs.get(id).status !== 'live') remove(id)
        failures.delete(id)
      } else if (before !== after && failures.get(id) === 'offline') {
        failures.delete(id)
      }
    }
    pump()
  }, { flush: 'sync' })

  onScopeDispose(() => {
    disposed = true
    clearInterval(statsTimer)
    for (const type of documentEvents) globalThis.document?.removeEventListener(type, visibility)
    for (const type of windowEvents) globalThis.window?.removeEventListener(type, visibility)
    globalThis.window?.removeEventListener('resize', pixelScaleChanged)
    stopAll()
  })

  return { state, start, stop, stopMany, stopAll, stream, firstFrame, mediaError, endpoint, setControlTargets,
    ageSeconds, iceLost, quality, health, details, displays, display, selectDisplay, receipt, recovering, retryFrame, freshTimeout,
    acquireControl, releaseControl, cursor }
}
