import { computed, onScopeDispose, reactive, ref, shallowReactive, watch, watchEffect } from 'vue'
import { videoTargets } from './wallQuality.js'
import { startWallPreview } from './wallPreview.js'

const MAX_SESSIONS = 9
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
      if (row && !row.offline) devices.set(id, row.accessCode)
    }
    return devices
  })
  let disposed = false
  const quality = reactive({ fps: 0, mbps: 20, measured: -1 })
  const hidden = ref(!!globalThis.document?.hidden)
  const group = ref({ ids: [], source: '' })
  const clock = ref(Date.now())
  function setControlTargets(ids, source) { group.value = { ids: [...ids], source } }
  function ageSeconds(id) {
    const job = jobs.get(id)
    return job?.lastFrame && job.visible !== false ? Math.max(0, Math.floor((clock.value - job.lastFrame) / 1000)) : -1
  }
  function iceLost(id) { return !!jobs.get(id)?.lost }
  function endpoint(id) {
    const job = jobs.get(id)
    return job?.status === 'live' && !job.lost ? job.endpoint || null : null
  }
  function visibility() { hidden.value = !!document.hidden }
  globalThis.document?.addEventListener('visibilitychange', visibility)
  const plans = computed(() => {
    const targets = [...jobs].map(([id, job]) => ({
      id, ready: job.status === 'live',
      visible: !hidden.value && (!view.visibleIds || view.visibleIds.value.includes(id) || group.value.ids.includes(id)),
      focus: (group.value.source || view.focusId?.value) === id,
      pinned: view.pinnedIds?.value?.includes(id), secondary: view.secondaryIds?.value?.includes(id),
      size: view.sizes?.value?.[id],
    }))
    return videoTargets(targets, quality)
  })
  watchEffect(cleanup => {
    const list = plans.value
    if (!list.length) return
    const timer = setTimeout(() => {
      for (const plan of list) {
        const job = jobs.get(plan.id)
        if (!job) continue
        job.visible = plan.enable
        job.stop?.setQuality?.(plan)
      }
    }, 180)
    cleanup(() => clearTimeout(timer))
  })
  let statsTimer, sampling = false
  async function sample() {
    clock.value = Date.now()
    if (sampling) return
    sampling = true
    let bps = 0, samples = 0
    try {
      await Promise.all([...jobs].map(async ([id, job]) => {
        if (job.status !== 'live' || !job.stop?.videoStats) return
        try {
          const stats = await job.stop.videoStats()
          if (jobs.get(id) !== job || !stats) return
          const at = Date.now()
          if (job.stats && at > job.stats.at) {
            bps += Math.max(0, stats.bytes - job.stats.bytes) * 8000 / (at - job.stats.at)
            if (stats.frames > job.stats.frames) job.lastFrame = at
            samples++
          }
          job.stats = { ...stats, at }
        } catch { /* receiver closed during sampling */ }
      }))
      quality.measured = samples ? bps / 1e6 : -1
    } finally { sampling = false }
  }
  watch(() => jobs.size > 0, running => {
    clearInterval(statsTimer)
    quality.measured = -1
    if (running) statsTimer = setInterval(sample, 1000)
  })

  function state(id) {
    const device = catalog.value.get(id)
    if (!scope.value || !device) return 'unavailable'
    if (device.offline) return 'offline'
    return jobs.get(id)?.status || failures.get(id) || (device.accessCode ? 'idle' : 'auth')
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
    // Waiting for decoded video still consumes a connection slot. Only a
    // confirmed frame, cancellation or failure lets the next device start.
    let available = MAX_CONNECTING
    for (const job of jobs.values()) {
      if (job.status === 'connecting' || job.status === 'waiting') available--
    }
    for (const [id, job] of jobs) {
      if (available <= 0) break
      if (job.status !== 'queued') continue
      available--
      job.status = 'connecting'
      job.stop = startWallPreview({
        deviceId: id,
        accessCode: job.manualCode || eligible.value.get(id),
        onEndpoint(value) { if (jobs.get(id) === job) job.endpoint = value },
        onLink(lost) { if (jobs.get(id) === job) job.lost = lost },
        onStream(source) {
          if (jobs.get(id) !== job) return
          job.timer = setTimeout(() => fail(id, job, 'timeout'), FIRST_FRAME_TIMEOUT)
          job.status = 'waiting'
          job.stream = source
        },
        onError: reason => fail(id, job, reason),
      })
      job.manualCode = ''
    }
  }

  function start(id, manualCode = '') {
    if (disposed || !scope.value || !eligible.value.has(id) || jobs.has(id)) return true
    if (!manualCode && state(id) === 'auth') return true
    // Reserve capacity at enqueue time. Excess requests never start later.
    if (jobs.size >= MAX_SESSIONS) return false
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
    if (element?.requestVideoFrameCallback) {
      // Prefer presentation times, with WebRTC decoder stats as a fallback
      // for hidden elements and browsers without video frame callbacks.
      const frame = () => {
        if (jobs.get(id) !== job || element.srcObject !== source) return
        job.lastFrame = Date.now()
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

  watch([scope, eligible, catalog], ([key, devices, rows], [previousKey, previous, previousRows]) => {
    if (!key || key !== previousKey) return stopAll()
    for (const id of [...jobs.keys(), ...failures.keys()]) {
      if (!devices.has(id)) remove(id)
      else if (previous.get(id) !== devices.get(id)
        || (rows !== previousRows && failures.get(id) === 'offline')) failures.delete(id)
    }
    pump()
  }, { flush: 'sync' })

  globalThis.window?.addEventListener('pagehide', stopAll)
  onScopeDispose(() => {
    disposed = true
    clearInterval(statsTimer)
    globalThis.document?.removeEventListener('visibilitychange', visibility)
    globalThis.window?.removeEventListener('pagehide', stopAll)
    stopAll()
  })

  return { state, start, stop, stopMany, stopAll, stream, firstFrame, mediaError, endpoint, setControlTargets, ageSeconds, iceLost, quality }
}
