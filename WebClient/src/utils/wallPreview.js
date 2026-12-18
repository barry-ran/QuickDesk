import { userApi } from '../api/userApi.js'
import { userSync } from '../api/userSync.js'
import { accountTicket, trustedTicket } from '../api/deviceAccess.js'
import { IceConfigFetcher } from '../../js/ice-config-fetcher.js'
import { readIceTransportPolicy } from '../../js/storage/ice-policy.js'
import { Session, SessionState } from '../../js/protocol/session.js'
import { SessionRole } from '../../js/protocol/session-role.js'
import { decodeControlMessage, encodeControlMessage, encodeEventMessage } from '../../js/protocol/protobuf-messages.js'

const CONNECT_TIMEOUT = 20_000

function failureReason(code, status, authorization = 'auth') {
  if (code === 'TURN_UNAVAILABLE') return 'relayUnavailable'
  if (status === 429 || code === 'TOO_MANY_ATTEMPTS' || code === 'RATE_LIMITED') return 'limited'
  if (code === 'HOST_OFFLINE' || code === 'PEER_DISCONNECTED') return 'offline'
  if (status === 503 || code === 'SERVICE_UNAVAILABLE' || code === 'PRESENCE_UNAVAILABLE') return 'serviceError'
  if (['TRUST_MISSING', 'TRUST_INVALID', 'TRUST_SCOPE', 'TRUST_STORAGE'].includes(code)) return 'trustError'
  if (['INVALID_CODE', 'AUTH_INVALID', 'TOKEN_INVALID'].includes(code)) return authorization
  if (authorization !== 'auth' && ['UNAUTHORIZED', 'TOKEN_EXPIRED', 'FORBIDDEN', 'ACCESS_FAILED',
    'ACCESS_UNSUPPORTED', 'ACCESS_CODE_DISABLED'].includes(code)) return authorization
  if (code === 'TIMEOUT' || status === 408 || status === 504) return 'timeout'
  return 'failed'
}

// The preview never installs input listeners. A separate, explicit group
// review can acquire an endpoint only for an identified display and session.
export function startWallPreview({ deviceId, accessCode, account = false, trust, onStream, onError, onEndpoint, onLink, onDisplays, onHeartbeat, onSync, onCursor }) {
  const controller = new AbortController()
  const authorization = account ? 'accountError' : trust ? 'trustError' : 'auth'
  const report = userSync.trackConnection(deviceId)
  const { signal } = controller
  let session, videoTrack, disconnectTimer
  let control, events, stream, streamId, layout, current, previous, reviewedChannel
  const tracks = new Map()
  let selected = '', preferred = ''
  let extended = false
  let supportsAck = false, syncNumber = 0, syncTimer
  let sequence = 0, heartbeat
  const pending = new Map()
  let quality = { enable: true, fps: 5, bps: 0 }
  let role
  function sendControl(message) {
    control.send(encodeControlMessage(message))
  }
  function sync(refresh = false) {
    if (!supportsAck || signal.aborted || control?.readyState !== 'open') return false
    clearTimeout(syncTimer)
    const data = String(syncNumber = syncNumber % 2147483647 + 1)
    onSync?.('pending')
    syncTimer = setTimeout(() => onSync?.('unconfirmed'), 5000)
    try {
      sendControl({ extensionMessage: { type: 'qd-wall-sync', data } })
      if (refresh && quality.enable) sendControl({ extensionMessage: { type: 'qd-wall-refresh', data } })
      return true
    } catch {
      clearTimeout(syncTimer)
      onSync?.('unconfirmed')
      return false
    }
  }

  function endHeartbeat() {
    if (heartbeat == null) return
    clearInterval(heartbeat)
    heartbeat = null
    pending.clear()
    onHeartbeat?.('end')
  }
  function updateHeartbeat() {
    if (!extended || !quality.enable || signal.aborted || control?.readyState !== 'open') return endHeartbeat()
    if (heartbeat != null) return
    function ping() {
      if (control?.readyState !== 'open' || signal.aborted) return endHeartbeat()
      const data = String(++sequence)
      if (pending.size >= 4) pending.delete(pending.keys().next().value)
      pending.set(data, Date.now())
      try { sendControl({ extensionMessage: { type: 'qd-wall-ping', data } }) }
      catch { fail('failed') }
    }
    onHeartbeat?.('begin')
    heartbeat = setInterval(ping, 3000)
    ping()
  }
  function acceptPong({ type, data }) {
    if (type !== 'qd-wall-pong' || !pending.has(data)) return
    const rtt = Date.now() - pending.get(data)
    for (const id of pending.keys()) {
      pending.delete(id)
      if (id === data) break
    }
    if (rtt >= 0 && rtt < 12000) onHeartbeat?.('pong', rtt)
  }

  function displays() {
    const known = new Map()
    for (const screen of layout?.videoTracks || []) {
      if (screen.mediaStreamId) known.set(screen.mediaStreamId, screen)
    }
    // Older peers may send multiple identifiable tracks without a layout.
    // These are viewable but not eligible for input without original geometry.
    if (!known.size) for (const id of tracks.keys()) if (id) known.set(id, { mediaStreamId: id })
    return [...known.values()]
  }
  function useDisplay(requested) {
    const choices = displays()
    const valid = id => id && choices.some(screen => screen.mediaStreamId === id)
    const primary = layout?.primaryScreenId == null ? null :
      choices.find(screen => screen.screenId === layout.primaryScreenId)?.mediaStreamId
    if (requested && valid(requested)) preferred = requested
    const id = valid(preferred) ? preferred : valid(primary) ? primary :
      valid(selected) ? selected : choices[0]?.mediaStreamId || ''
    const track = tracks.get(id)
    selected = id
    // Detach the prior identity before publishing the new video. Ownership of
    // key/button releases stays with the previously reviewed event channel.
    if (streamId !== id || videoTrack !== track) {
      current = null
      onEndpoint?.(null)
      if (stream) onStream(null)
      videoTrack = track
      streamId = id
      stream = track ? new MediaStream([track]) : null
      if (stream) {
        clearTimeout(timer)
        timer = null
        onStream(stream)
      }
    }
    onDisplays?.(choices, selected, extended)
    applyQuality()
    publish()
  }

  function publish() {
    const tracks = layout?.videoTracks || []
    const display = tracks.find(row => row.mediaStreamId && row.mediaStreamId === streamId)
    // Never guess which monitor a video track represents. Replacing an endpoint
    // invalidates the reviewed group even if the device ID has not changed.
    const channel = events
    const ready = stream && channel?.readyState === 'open' && control?.readyState === 'open'
      && display?.width > 0 && display.height > 0 && !signal.aborted
    const geometry = ready ? {
      width: display.width, height: display.height,
      originX: display.positionX ?? 0, originY: display.positionY ?? 0,
      displayId: display.screenId,
    } : null
    if (ready && current && current.stream === stream && reviewedChannel === channel &&
        Object.keys(geometry).every(k => current[k] === geometry[k])) return
    reviewedChannel = channel
    current = ready ? {
      ...geometry, stream,
      send({ keyEvent, mouseEvent }) {
        if (signal.aborted || channel.readyState !== 'open' || (!keyEvent && !mouseEvent)) return false
        // When review is revoked, only releases to the original channel are safe.
        if ((current !== this || !role?.canControl) && !(keyEvent?.pressed === false || mouseEvent?.buttonDown === false)) return false
        try {
          channel.send(encodeEventMessage({ timestamp: Date.now(), keyEvent, mouseEvent }))
          return true
        } catch { return false }
      },
    } : null
    onEndpoint?.(current)
  }

  function applyQuality() {
    if (signal.aborted || control?.readyState !== 'open') return
    try {
      const active = quality.enable
      let changed = false
      const resumed = active && previous?.enable === false
      if (!previous || previous.enable !== active || (active && (previous.fps !== quality.fps ||
          previous.width !== quality.width || previous.height !== quality.height || previous.selected !== selected))) {
        // Older hosts can implicitly resume capture when a target rate is set.
        // A pause must be an enable-only packet, including while changing tabs.
        const videoControl = active ? { enable: true, targetFramerate: quality.fps } : { enable: false }
        if (active && quality.width && quality.height) {
          videoControl.previewMaxWidth = quality.width
          videoControl.previewMaxHeight = quality.height
        }
        if (active && (selected || previous?.selected)) videoControl.previewStreamId = selected
        sendControl({ videoControl })
        changed = true
      }
      if (quality.enable && (previous?.bps || quality.bps) && previous?.bps !== quality.bps) {
        sendControl({ peerConnectionParameters: {
          preferredMinBitrateBps: 0, preferredMaxBitrateBps: quality.bps || 100_000_000,
        } })
        changed = true
      }
      previous = active ? { ...quality, selected } : { ...previous, enable: false }
      if (changed) sync(resumed)
      updateHeartbeat()
    } catch { fail('failed') }
  }

  function bindChannel(channel) {
    if (channel.label === 'event') {
      events = channel
      channel.addEventListener?.('open', publish, { signal })
      channel.addEventListener?.('close', publish, { signal })
      publish()
    }
    if (channel.label !== 'control') return
    endHeartbeat()
    clearTimeout(syncTimer)
    supportsAck = false
    onSync?.('legacy')
    extended = false
    layout = null
    control = channel
    role?.close()
    role = new SessionRole('preview', (type, data) => sendControl({ extensionMessage: { type, data } }),
      value => {
        if (value !== 'control') onCursor?.(null)
        if (value === 'denied') onEndpoint?.(null)
      }, !account && trust?.role !== 'control' && accessCode.startsWith('QDI1-'))
    publish()
    channel.binaryType = 'arraybuffer'
    channel.addEventListener?.('message', event => {
      if (control !== channel) return
      try {
        const message = decodeControlMessage(new Uint8Array(event.data))
        // The host composites its own cursor for preview and view-only roles.
        if (message.cursorShape && role.canControl) onCursor?.(message.cursorShape)
        if (role.accept(message.extensionMessage)) return
        if (message.extensionMessage) acceptPong(message.extensionMessage)
        if (supportsAck && syncNumber && message.extensionMessage?.type === 'qd-wall-ack' &&
            message.extensionMessage.data === String(syncNumber)) {
          clearTimeout(syncTimer)
          onSync?.('confirmed')
        }
        if (message.capabilities) {
          role.discover(message.capabilities.capabilities || '')
          const capable = message.capabilities.capabilities?.split(/\s+/).includes('qd-wall-ack') || false
          if (capable && !supportsAck) { supportsAck = true; sync() }
          extended = message.capabilities.capabilities?.split(/\s+/).includes('qd-wall-preview') || false
          onDisplays?.(displays(), selected, extended)
          updateHeartbeat()
        }
        if (!message.videoLayout) return
        layout = message.videoLayout
      } catch { return }
      useDisplay()
    }, { signal })
    channel.addEventListener?.('close', () => {
      if (channel === control) { endHeartbeat(); publish() }
    }, { signal })
    function configure() {
      if (signal.aborted || channel !== control || channel.readyState !== 'open') return
      try {
        channel.send(encodeControlMessage({ capabilities: { capabilities: 'qd-wall-preview qd-wall-ack ' + role.capabilities } }))
        channel.send(encodeControlMessage({ audioControl: { enable: false } }))
        previous = null
        applyQuality()
        publish()
      } catch { fail('failed') }
    }
    if (channel.readyState === 'open') configure()
    else channel.addEventListener('open', configure, { once: true, signal })
  }
  let timer = setTimeout(() => fail('timeout'), CONNECT_TIMEOUT)

  function stop() {
    if (signal.aborted) return
    clearTimeout(timer)
    clearTimeout(disconnectTimer)
    role?.close()
    clearTimeout(syncTimer)
    endHeartbeat()
    if (control?.readyState === 'open') {
      try {
        sendControl({ videoControl: { enable: true, previewMaxWidth: 0, previewMaxHeight: 0, previewStreamId: '' } })
      } catch { /* closing transport */ }
    }
    current = null
    onEndpoint?.(null)
    controller.abort()
    for (const track of tracks.values()) track.stop()
    tracks.clear()
    session?.disconnect()
    videoTrack = session = null
  }

  function fail(reason) {
    if (signal.aborted) return
    stop()
    onError(reason)
  }

  function receiveTrack({ detail: { track, streams } }) {
    if (track.kind !== 'video') {
      track.stop()
      return
    }
    const id = streams?.[0]?.id || ''
    if (tracks.get(id) === track || track.readyState === 'ended') return
    const replaced = tracks.get(id)
    tracks.set(id, track)
    replaced?.stop()
    track.addEventListener('ended', () => {
      if (tracks.get(id) !== track) return
      tracks.delete(id)
      if (!tracks.size) return fail('failed')
      useDisplay(id === selected ? [...tracks.keys()][0] : selected)
    }, { signal })
    useDisplay()
  }

  async function connect() {
    if (signal.aborted) return
    if (!accessCode && !account && !trust) return fail('auth')
    const signalingUrl = userApi.getServerUrl()
    let result
    if (account || trust) {
      if (trust && !['control', 'view'].includes(trust.role)) return fail('trustError')
      const grant = account ? await accountTicket(userApi,deviceId,'control',signal)
        : await trustedTicket(userApi,deviceId,trust.key,trust.role,signal)
      accessCode = grant.accessCode
      result = { ok:true, data:{ signal_token:grant.signalToken, invite_role:grant.inviteRole } }
    } else result = await userApi.verifyAccessCode(deviceId, accessCode, { signal })
    if (signal.aborted) return
    if (!result.ok || !result.data?.signal_token) {
      report(result.code)
      return fail(failureReason(result.code, result.status))
    }
    if (accessCode.startsWith('QDI1-') && !['control', 'view'].includes(result.data.invite_role)) return fail(authorization)

    const iceServers = await new IceConfigFetcher(signalingUrl).getIceServers(signal)
    if (signal.aborted) return
    if (signalingUrl !== userApi.getServerUrl()) return fail('failed')
    session = new Session({
      signalingUrl, iceServers,
      iceTransportPolicy: readIceTransportPolicy(),
      preferredVideoCodec: localStorage.getItem('quickdesk_video_codec') || 'AV1',
    })
    session.addEventListener('stateChange', ({ detail: { newState, reason } }) => {
      if (newState === SessionState.CONNECTED) onLink?.(false)
      if (newState === SessionState.FAILED || newState === SessionState.CLOSED) {
        report(reason)
        fail(failureReason(reason, undefined, authorization))
      }
    }, { signal })
    session.addEventListener('signalingDisconnected', () => fail('failed'), { signal })
    session.addEventListener('iceDisconnected', () => {
      onLink?.(true)
      // Brief network changes may recover without another access-code check.
      clearTimeout(disconnectTimer)
      disconnectTimer = setTimeout(() => {
        if (session?.pc?.iceConnectionState === 'disconnected') fail('timeout')
        else onLink?.(false)
      }, 5_000)
    }, { signal })
    session.addEventListener('track', receiveTrack, { signal })
    session.addEventListener('datachannel', ({ detail }) => bindChannel(detail.channel), { signal })
    await session.connect(deviceId, accessCode, result.data.signal_token)
  }

  stop.setQuality = target => {
    if (!target.enable) {
      clearTimeout(timer)
      timer = null
    } else if (!quality.enable && !stream && timer == null) {
      timer = setTimeout(() => fail('timeout'), CONNECT_TIMEOUT)
    }
    quality = target
    applyQuality()
  }
  stop.selectDisplay = id => {
    if (signal.aborted || !displays().some(row => row.mediaStreamId === id)) return false
    useDisplay(id)
    return true
  }
  stop.refresh = () => sync(true)
  stop.requestRole = value => role?.request(value) ?? false
  stop.videoStats = async () => {
    if (!session?.pc?.getStats || !videoTrack) return null
    const track = videoTrack
    const stats = await session.pc.getStats()
    if (signal.aborted || track !== videoTrack) return null
    let bytes = 0, selectedBytes = 0, frames = 0, pair
    stats.forEach(report => {
      if (report.type === 'inbound-rtp' && report.kind === 'video') {
        bytes += report.bytesReceived || 0
        if (report.trackIdentifier === track.id || tracks.size === 1) {
          selectedBytes += report.bytesReceived || 0
          frames += report.framesDecoded || 0
        }
      }
      if (report.type === 'transport' && report.selectedCandidatePairId)
        pair = stats.get(report.selectedCandidatePairId) || pair
      if (!pair && report.type === 'candidate-pair' && report.nominated && report.state === 'succeeded') pair = report
    })
    return { bytes, selectedBytes, frames, responses: pair?.responsesReceived,
      checks: pair?.requestsSent, rtt: pair?.currentRoundTripTime * 1000 }
  }
  // Even local validation failure must arrive after the caller receives stop.
  Promise.resolve().then(connect).catch(error => {
    if (signal.aborted) return
    report(error?.message)
    fail(failureReason(error?.message, undefined, authorization))
  })
  return stop
}
