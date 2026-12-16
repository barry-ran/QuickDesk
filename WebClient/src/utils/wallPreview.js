import { userApi } from '../api/userApi.js'
import { IceConfigFetcher } from '../../js/ice-config-fetcher.js'
import { Session, SessionState } from '../../js/protocol/session.js'
import { encodeControlMessage } from '../../js/protocol/protobuf-messages.js'

const CONNECT_TIMEOUT = 20_000

function failureReason(code, status) {
  if (status === 429 || code === 'TOO_MANY_ATTEMPTS' || code === 'RATE_LIMITED') return 'limited'
  if (code === 'HOST_OFFLINE' || code === 'PEER_DISCONNECTED') return 'offline'
  if (code === 'INVALID_CODE' || code === 'AUTH_INVALID' || code === 'TOKEN_INVALID') return 'auth'
  if (code === 'TIMEOUT' || status === 408 || status === 504) return 'timeout'
  return 'failed'
}

// The host expects both event and control channels for the handshake. Never
// attach the interactive client's input, clipboard or file handlers to either.
function configureVideo(channel, signal, fail) {
  if (channel.label !== 'control') return
  function configure() {
    if (signal.aborted || channel.readyState !== 'open') return
    try {
      // HostControlDispatcher processes one command per ControlMessage.
      channel.send(encodeControlMessage({ capabilities: { capabilities: '' } }))
      channel.send(encodeControlMessage({ audioControl: { enable: false } }))
      channel.send(encodeControlMessage({ videoControl: { enable: true, targetFramerate: 5 } }))
    } catch {
      fail('failed')
    }
  }
  if (channel.readyState === 'open') configure()
  else channel.addEventListener('open', configure, { once: true, signal })
}

// One independently cancellable session per visible device. No session handoff
// storage, URL credentials, or shared token. A track is not a rendered frame:
// the caller waits for its video element before marking the tile live.
export function startWallPreview({ deviceId, accessCode, onStream, onError }) {
  const controller = new AbortController()
  const { signal } = controller
  let session, videoTrack, disconnectTimer
  const timer = setTimeout(() => fail('timeout'), CONNECT_TIMEOUT)

  function stop() {
    if (signal.aborted) return
    clearTimeout(timer)
    clearTimeout(disconnectTimer)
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

  function receiveTrack({ detail: { track } }) {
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
    onStream(new MediaStream([videoTrack]))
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
      if (newState === SessionState.FAILED || newState === SessionState.CLOSED) {
        fail(failureReason(reason))
      }
    }, { signal })
    session.addEventListener('signalingDisconnected', () => fail('failed'), { signal })
    session.addEventListener('iceDisconnected', () => {
      // Brief network changes may recover without another access-code check.
      clearTimeout(disconnectTimer)
      disconnectTimer = setTimeout(() => {
        if (session?.pc?.iceConnectionState === 'disconnected') fail('timeout')
      }, 5_000)
    }, { signal })
    session.addEventListener('track', receiveTrack, { signal })
    session.addEventListener('datachannel', ({ detail }) => configureVideo(detail.channel, signal, fail), { signal })
    await session.connect(deviceId, accessCode, result.data.signal_token)
  }

  // Even local validation failure must arrive after the caller receives stop.
  Promise.resolve().then(connect).catch(() => fail('failed'))
  return stop
}
