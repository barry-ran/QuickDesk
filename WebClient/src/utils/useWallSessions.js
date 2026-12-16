import { computed, onScopeDispose, shallowReactive, watch } from 'vue'
import { startWallPreview } from './wallPreview.js'

const MAX_SESSIONS = 9
const MAX_CONNECTING = 4
const FIRST_FRAME_TIMEOUT = 15_000

export function useWallSessions(catalog, members, scope) {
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
    // Do not advance the queue during bulk cancellation.
    for (const id of jobs.keys()) remove(id)
    failures.clear()
  }

  function firstFrame(id, source) {
    const job = jobs.get(id)
    if (!source || job?.stream !== source || job.status !== 'waiting') return
    clearTimeout(job.timer)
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
    globalThis.window?.removeEventListener('pagehide', stopAll)
    stopAll()
  })

  return { state, start, stop, stopMany, stopAll, stream, firstFrame, mediaError }
}
