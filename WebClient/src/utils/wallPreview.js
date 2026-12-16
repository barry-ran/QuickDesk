import { userApi } from '../api/userApi.js'
import { IceConfigFetcher } from '../../js/ice-config-fetcher.js'
import { Session, SessionState } from '../../js/protocol/session.js'
import { decodeControlMessage, encodeControlMessage, encodeEventMessage } from '../../js/protocol/protobuf-messages.js'

const CONNECT_TIMEOUT = 20_000

function failureReason(code, status) {
  if (status === 429 || code === 'TOO_MANY_ATTEMPTS' || code === 'RATE_LIMITED') return 'limited'
  if (code === 'HOST_OFFLINE' || code === 'PEER_DISCONNECTED') return 'offline'
  if (code === 'INVALID_CODE' || code === 'AUTH_INVALID' || code === 'TOKEN_INVALID') return 'auth'
  if (code === 'TIMEOUT' || status === 408 || status === 504) return 'timeout'
  return 'failed'
}

// The preview never installs input listeners. A separate, explicit group
// review can acquire an endpoint only for an identified display and session.
export function startWallPreview({ deviceId, accessCode, onStream, onError, onEndpoint, onLink }) {
  const controller = new AbortController()
  const { signal } = controller
  let session, videoTrack, disconnectTimer
  let control, events, stream, streamId, layout, current, previous, reviewedChannel
  let quality = { enable: true, fps: 5, bps: 0 }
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
    if (ready && current && reviewedChannel === channel && Object.keys(geometry).every(k => current[k] === geometry[k])) return
    reviewedChannel = channel
    current = ready ? {
      ...geometry, stream,
      send({ keyEvent, mouseEvent }) {
        if (signal.aborted || channel.readyState !== 'open' || (!keyEvent && !mouseEvent)) return false
        // When review is revoked, only releases to the original channel are safe.
        if (current !== this && !(keyEvent?.pressed === false || mouseEvent?.buttonDown === false)) return false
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
      if (!previous || previous.enable !== quality.enable || previous.fps !== quality.fps)
        control.send(encodeControlMessage({ videoControl: { enable: quality.enable, targetFramerate: quality.fps } }))
      if (quality.enable && (previous?.bps || quality.bps) && previous?.bps !== quality.bps) {
        // Reset a prior preference to the normal client ceiling when unlimited.
        control.send(encodeControlMessage({ peerConnectionParameters: {
          preferredMaxBitrateBps: quality.bps || 100 * 1024 * 1024,
        } }))
      }
      previous = quality.enable ? quality : { ...quality, bps: previous?.bps || 0 }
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
    layout = null
    control = channel
    publish()
    channel.binaryType = 'arraybuffer'
    channel.addEventListener?.('message', event => {
      if (control !== channel) return
      try {
        const message = decodeControlMessage(new Uint8Array(event.data))
        if (!message.videoLayout) return
        layout = message.videoLayout
      } catch { layout = null }
      publish()
    }, { signal })
    channel.addEventListener?.('close', publish, { signal })
    function configure() {
      if (signal.aborted || channel !== control || channel.readyState !== 'open') return
      try {
        channel.send(encodeControlMessage({ capabilities: { capabilities: '' } }))
        channel.send(encodeControlMessage({ audioControl: { enable: false } }))
        previous = null
        applyQuality()
        publish()
      } catch { fail('failed') }
    }
    if (channel.readyState === 'open') configure()
    else channel.addEventListener('open', configure, { once: true, signal })
  }
  const timer = setTimeout(() => fail('timeout'), CONNECT_TIMEOUT)

  function stop() {
    if (signal.aborted) return
    clearTimeout(timer)
    clearTimeout(disconnectTimer)
    current = null
    onEndpoint?.(null)
    controller.abort()
    videoTrack?.stop()
    session?.disconnect()
    videoTrack = session = null
  }

  function fail(reason) {
    if (signal.aborted) return
    stop()
    onError(reason)
  }

  function receiveTrack({ detail: { track, streams } }) {
    if (track === videoTrack) return
    if (track.kind !== 'video' || videoTrack) {
      track.stop()
      return
    }
    if (track.readyState === 'ended') return fail('failed')
    videoTrack = track
    videoTrack.addEventListener('ended', () => fail('failed'), { signal })
    clearTimeout(timer)
    // Never use the remote stream directly: it may include an audio track.
    streamId = streams?.[0]?.id
    stream = new MediaStream([videoTrack])
    onStream(stream)
    publish()
  }

  async function connect() {
    if (signal.aborted) return
    if (!accessCode) return fail('auth')
    const signalingUrl = userApi.getServerUrl()
    const result = await userApi.verifyAccessCode(deviceId, accessCode, { signal })
    if (signal.aborted) return
    if (!result.ok || !result.data?.signal_token) return fail(failureReason(result.code, result.status))

    const iceServers = await new IceConfigFetcher(signalingUrl).getIceServers(signal)
    if (signal.aborted) return
    if (signalingUrl !== userApi.getServerUrl()) return fail('failed')
    session = new Session({
      signalingUrl, iceServers,
      preferredVideoCodec: localStorage.getItem('quickdesk_video_codec') || 'AV1',
    })
    session.addEventListener('stateChange', ({ detail: { newState, reason } }) => {
      if (newState === SessionState.CONNECTED) onLink?.(false)
      if (newState === SessionState.FAILED || newState === SessionState.CLOSED) {
        fail(failureReason(reason))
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
    quality = target
    applyQuality()
  }
  stop.videoStats = async () => {
    if (!session?.pc?.getStats || !videoTrack) return null
    const stats = await session.pc.getStats(videoTrack)
    let bytes = 0, frames = 0
    stats.forEach(report => {
      if (report.type === 'inbound-rtp' && report.kind === 'video') {
        bytes += report.bytesReceived || 0
        frames += report.framesDecoded || 0
      }
    })
    return { bytes, frames }
  }
  // Even local validation failure must arrive after the caller receives stop.
  Promise.resolve().then(connect).catch(() => fail('failed'))
  return stop
}
