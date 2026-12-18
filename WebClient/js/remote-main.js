import { filesFromDataTransfer } from './files/browser-files.js';
import { archiveFolder } from './files/folder-archive.js';
/**
 * remote-main.js - 远程桌面页面入口
 *
 * 从 URL 参数获取连接信息，建立远程桌面会话
 * 由 index.html 通过 window.open 打开
 */

import { Session, SessionState } from './protocol/session.js';
import { DataChannelHandler } from './protocol/datachannel-handler.js';
import { MouseHandler } from './input/mouse-handler.js';
import { KeyboardHandler } from './input/keyboard-handler.js';
import { MobileKeyboard } from './input/mobile-keyboard.js';
import { TouchHandler } from './input/touch-handler.js';
import { ClipboardHandler } from './input/clipboard-handler.js';
import { CursorRenderer } from './ui/cursor-renderer.js';
import { MouseButton } from './protocol/protobuf-messages.js';
import { VideoStats } from './ui/video-stats.js';
import { FloatingToolbar } from './ui/floating-toolbar.js';
import { IceConfigFetcher } from './ice-config-fetcher.js';
import { readIceTransportPolicy } from './storage/ice-policy.js';
import { t, applyI18n, getLocale, setLocale } from './i18n.js';
import { userApi } from './api/user-api.js?v=2';
import { SkillBridgeClient } from './protocol/skill-bridge-client.js';
import { SessionRole } from './protocol/session-role.js';
import { ConnectionPhases } from './protocol/connection-phases.js';
import { ConnectionHistory } from './storage/connection-history.js';
import { remotePreferences } from './storage/remote-preferences.js';
import { remoteScope } from './storage/remote-scope.js';
import { RemoteFileManager } from './files/remote-file-manager.js';
import { FileManagerPanel } from './files/file-manager-panel.js';
import { RestrictedFilePanel } from './files/restricted-file-panel.js';
import { browserCapability, folderCapability } from './protocol/file-browser.js';

export class RemoteDesktopApp {
    constructor() {
        this.session = null;
        this.dcHandler = null;
        this.mouseHandler = null;
        this.keyboardHandler = null;
        this.touchHandler = null;
        this.clipboardHandler = null;
        this._isMobile = this._detectMobile();
        this._connectStartTime = 0;
        this._deviceId = '';
        this._connectionRecorded = false;
        this.cursorRenderer = null;
        this.videoStats = null;
        this.floatingToolbar = null;
        this.skillBridge = null;
        this.fileManager = null;
        this.fileManagerPanel = null;
        this._supportsFileManager = false;

        this._receivedStreams = null;
        this._selectedStreamId = null;
        this._pendingAudioTrack = null;
        this._remoteWidth = 0;
        this._remoteHeight = 0;
        this._currentDisplayList = [];
        this._activeDisplayIndex = 0;
        this._supportsVirtualDisplay = false;
    }

    /**
     * 检测是否为移动设备（手机/平板）
     * 仅靠 touch 能力检测不可靠，Windows 桌面也可能报 maxTouchPoints > 0
     * 需要结合 UA、屏幕尺寸和指针能力综合判断
     */
    _detectMobile() {
        const ua = navigator.userAgent || '';
        // Check UA for common mobile identifiers
        if (/Android|iPhone|iPad|iPod/i.test(ua)) {
            // iPad with desktop UA: navigator.platform or maxTouchPoints
            return true;
        }
        // iPad on iOS 13+ uses desktop UA but has touch
        if (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1) {
            return true;
        }
        // Primary pointer is coarse (finger) and no fine pointer (mouse) available
        if (window.matchMedia) {
            const coarse = window.matchMedia('(pointer: coarse)').matches;
            const fine = window.matchMedia('(any-pointer: fine)').matches;
            if (coarse && !fine) {
                return true;
            }
        }
        // Keep the touch fallback stable in landscape and desktop-site mode.
        // A phone may expose a desktop UA and a fine pointer (paired mouse),
        // so neither UA nor pointer queries alone identify it. Use the screen
        // short edge, not viewport height (a short desktop window is not a phone).
        const screenShortEdge = Math.min(window.screen?.width || Infinity,
            window.screen?.height || Infinity);
        if (navigator.maxTouchPoints > 0 && (window.innerWidth <= 768 || screenShortEdge <= 768)) {
            return true;
        }
        return false;
    }

    async init() {
        this._initRemoteLangSelector();
        applyI18n();

        const params = new URLSearchParams(window.location.search);
        const serverUrl = params.get('server') || 'wss://qdsignaling.quickcoder.cc';
        const deviceId = params.get('device');
        // Legacy one-shot token URLs are consumed and scrubbed immediately.
        const signalTokenFromUrl = params.get('st');
        const reference = params.get('ref');
        const handoff = this._readHandoff(reference || signalTokenFromUrl);
        for (const name of ['ref','st','code']) params.delete(name);
        window.history.replaceState(window.history.state, '', window.location.pathname + '?' + params.toString());
        this._serverUrl = serverUrl;
        if (reference || signalTokenFromUrl) this._forgetCurrentAccessCode(deviceId);
        if ((reference || signalTokenFromUrl) && (!handoff || typeof handoff.access_code !== 'string' ||
            !handoff.access_code || handoff.device_id !== deviceId ||
            (reference && (handoff.server !== serverUrl || !Number.isFinite(handoff.created_at) ||
                Date.now() - handoff.created_at > 60000)))) {
            this._setConnectionState('failed', t('status.missingParams'));
            return;
        }
        let accessCode = handoff && handoff.access_code;
        this._remoteOs = handoff && handoff.remote_os || '';
        const preferredVideoCodec = params.get('codec') || '';
        this._lanClientId = handoff?.lanClientId || '';
        if (params.get('lan') && !this._lanClientId) {
            this._setConnectionState('failed', t('status.missingParams'));
            return;
        }
        if (this._lanClientId) {
            document.getElementById('btnRecord').hidden = true;
        } else {
            // Only the Vue shell owns token rotation. The remote tab must
            // never refresh a newer login against the original server.
            userApi.setBaseUrl(serverUrl);
        }

        let signalToken = handoff?.signal_token || signalTokenFromUrl;
        if (handoff) {
            this._scope = reference ? handoff.scope : null;
            this._invite = !!this._lanClientId || accessCode.startsWith('QDI1-');
            // Existing unscoped handoffs remain usable once. Neither an
            // invitation nor a LAN session may create local or cloud history.
            this._ordinaryCode = !this._invite && !handoff.access_source;
            this._allowHistory = !this._lanClientId && (this._invite
                ? handoff.access_source === 'grant'
                : this._ordinaryCode || handoff.access_source === 'legacy-account');
            this._initialRole = ['view','file'].includes(handoff.role) ? handoff.role : 'control';
            this._requestedDisplay = handoff.display;
        } else {
            const currentSession = this._readCurrentAccessCode(deviceId);
            this._scope = currentSession?.scope;
            this._ordinaryCode = !!currentSession;
            this._allowHistory = this._ordinaryCode;
            this._initialRole = ['view','file'].includes(currentSession?.role) ? currentSession.role : 'control';
            accessCode = currentSession?.access_code || '';
            this._remoteOs = currentSession?.remote_os || '';
            this._requestedDisplay = currentSession?.display;
            // On refresh, the URL's `st` is usually already consumed.
            // Re-verify the saved access_code to get a fresh one-shot
            // signal_token. As long as the access_code remains valid,
            // refresh can reconnect without asking the user to re-enter it.
            signalToken = await this._issueFreshSignalToken(deviceId, accessCode, serverUrl);
            if (signalToken === null) return;
        }

        if (!deviceId || !signalToken || !accessCode || (this._scope && !this._scopeCurrent())) {
            this._log(t('log.missingParams'), 'error');
            this._setConnectionState('failed', t('status.missingParams'));
            return;
        }

        const scoped = !!this._scope;
        if (scoped) {
            if (handoff && this._ordinaryCode) this._writeCurrentAccessCode(deviceId, accessCode, this._remoteOs);
            window.addEventListener('storage', () => {
                if (!this._scope || this._scopeCurrent()) return;
                this._scope = null;
                this._forgetCurrentAccessCode(deviceId);
                const retry = document.getElementById('phaseRetry');
                if (retry) retry.hidden = true;
            });
        }

        document.title = `QuickDesk - ${deviceId}`;
        document.getElementById('sessionRole')?.addEventListener('click', () => this._switchRole());
        if (this._initialRole === 'file') {
            for (const [name, action] of Object.entries({ Manager:'fileManager', Upload:'uploadFile',
                Download:'downloadFile', Transfers:'showTransfers', Exit:'disconnect' })) {
                document.getElementById('fileOnly' + name).onclick = () => this._handleToolbarAction({ action });
            }
        }
        document.getElementById('connDevice').textContent = deviceId;

        const remoteContainer = document.getElementById('remoteContainer');
        if (remoteContainer) {
            this.floatingToolbar = new FloatingToolbar(remoteContainer);
            this.floatingToolbar.addEventListener('action', (e) => this._handleToolbarAction(e.detail));
            this.floatingToolbar.addEventListener('settingChange', (e) => this._handleSettingChange(e.detail));
            this.floatingToolbar.setVisible(false);
        }

        if (this._isMobile) {
            this._setupMobileToolbar();
        }

        this._initLogDrawer();
        this._phases = new ConnectionPhases();
        this._markPhase('ICE_CONFIG');
        document.getElementById('phaseDetails')?.addEventListener('click', () => {
            document.getElementById('phaseReport').textContent = this._phases.summary(name => t('phase.' + name));
            document.getElementById('phaseDialog').showModal();
        });
        document.getElementById('phaseRetry')?.addEventListener('click', () => {
            if (this._ordinaryCode && this._scopeCurrent()) window.location.reload();
        });

        const statsOverlay = document.getElementById('statsOverlay');
        if (statsOverlay) {
            this.videoStats = new VideoStats(statsOverlay, null);
        }

        this._log(t('log.fetchingIce'));
        const fetcher = new IceConfigFetcher(serverUrl);
        const iceServers = this._lanClientId ? [] : await fetcher.getIceServers();
        if (scoped && !this._scopeCurrent()) {
            this._setConnectionState('failed', t('status.missingParams'));
            return;
        }
        this._log(t('log.iceServers', { count: iceServers.length }));

        await this._connect(serverUrl, deviceId, accessCode, signalToken, iceServers, preferredVideoCodec);
    }

    /**
     * Read the one-shot handoff envelope written by the launcher. Clears
     * it immediately so browser refresh won't accidentally reuse a
     * consumed signal_token (they're single-use server-side anyway, but
     * keep storage clean).
     */
    _readHandoff(signalToken) {
        if (!signalToken) return null;
        const key = `quickdesk_remote_handoff__${signalToken}`;
        try {
            const raw = sessionStorage.getItem(key);
            if (!raw) return null;
            const obj = JSON.parse(raw);
            try {
                sessionStorage.removeItem(key);
            } catch {}
            return obj;
        } catch {
            return null;
        }
    }

    _currentSessionKey(deviceId) {
        return `quickdesk_remote_session__${deviceId}`;
    }

    _scopeCurrent() {
        return !!this._scope && this._scope === remoteScope(this._serverUrl);
    }

    _forgetCurrentAccessCode(deviceId) {
        try {
            sessionStorage.removeItem(this._currentSessionKey(deviceId));
        } catch {}
    }

    _readCurrentAccessCode(deviceId) {
        if (!deviceId) return '';
        try {
            const raw = sessionStorage.getItem(this._currentSessionKey(deviceId));
            if (!raw) return '';
            const obj = JSON.parse(raw);
            if (obj?.device_id === deviceId && obj.scope && obj.scope === remoteScope(this._serverUrl) &&
                typeof obj.access_code === 'string' && !/^QD[ILT]1-/.test(obj.access_code)) return obj;
        } catch {
            // An unknown or malformed session cannot authorize a retry.
        }
        this._forgetCurrentAccessCode(deviceId);
        return null;
    }

    _writeCurrentAccessCode(deviceId, accessCode, remoteOs = '') {
        if (!this._ordinaryCode || !this._scopeCurrent() || /^QD[ILT]1-/.test(accessCode)) return;
        if (!deviceId || !accessCode) return;
        try {
            sessionStorage.setItem(this._currentSessionKey(deviceId), JSON.stringify({
                device_id: deviceId,
                scope: this._scope,
                access_code: accessCode,
                remote_os: remoteOs,
                display: this._requestedDisplay,
                role: this._initialRole,
                updated_at: Date.now(),
            }));
        } catch {}
    }

    _notifyOffline(deviceId, serverUrl) {
        if (!this._scopeCurrent() || !window.opener || window.opener.closed) {
            return;
        }
        try {
            window.opener.postMessage({ type: 'quickdesk-host-offline', deviceId, serverUrl }, window.location.origin);
        } catch {
            // 主页面已关闭或跳转，远控窗口仍然显示原始错误。
        }
    }

    async _issueFreshSignalToken(deviceId, accessCode, serverUrl) {
        if (!deviceId || !accessCode || !this._ordinaryCode || !this._scopeCurrent()) return '';
        try {
            const v = await userApi.verifyAccessCode(deviceId, accessCode);
            if (!this._scopeCurrent()) {
                this._forgetCurrentAccessCode(deviceId);
                return '';
            }
            if (!v || !v.ok || !v.data || !v.data.signal_token) {
                const reason = v?.code || (v?.status === 503 ? 'SERVICE_UNAVAILABLE' : !v?.status ? 'NETWORK_ERROR' : '');
                if (reason === 'HOST_OFFLINE') {
                    this._notifyOffline(deviceId, serverUrl);
                }
                if (['HOST_OFFLINE', 'SERVICE_UNAVAILABLE', 'PRESENCE_UNAVAILABLE', 'NETWORK_ERROR'].includes(reason)) {
                    this._setConnectionState('failed', t('status.reason.' + reason));
                    return null;
                }
                this._log('access-code verify did not return a signal_token', 'warning');
                return '';
            }
            return v.data.signal_token;
        } catch (e) {
            this._log(`verifyAccessCode error: ${e && e.message ? e.message : e}`, 'warning');
            return '';
        }
    }

    _initRemoteLangSelector() {
        const select = document.getElementById('remoteLangSelect');
        if (!select) return;
        select.value = getLocale();
        select.addEventListener('change', () => {
            setLocale(select.value);
            applyI18n();
            if (this.floatingToolbar) {
                this.floatingToolbar.refreshI18n();
            }
            this.fileManagerPanel?.refreshI18n();
        });
    }

    async _connect(serverUrl, deviceId, accessCode, signalToken, iceServers, preferredVideoCodec) {
        this._log(t('log.connectingTo', { deviceId }));
        this._deviceId = deviceId;
        if (!this._invite && this._initialRole !== 'file') this._preferences = remotePreferences(serverUrl, deviceId);
        this._connectStartTime = Date.now();
        this._connectionRecorded = false;

        // Set up userApi base URL for connection recording
        if (!this._lanClientId) userApi.setBaseUrl(serverUrl);
        if (preferredVideoCodec) {
            this._log(t('log.preferredCodec', { codec: preferredVideoCodec }));
        }

        try {
            this.session = new Session({
                lanClientId: this._lanClientId,
                signalingUrl: serverUrl,
                iceServers,
                iceTransportPolicy: this._lanClientId ? 'all' : readIceTransportPolicy(),
                preferredVideoCodec,
            });

            this.dcHandler?.destroy();
            this.dcHandler = new DataChannelHandler();
            this._setupSkillBridge();

            this.session.addEventListener('stateChange', (e) => {
                this._onSessionStateChange(e.detail);
            });

            this.session.addEventListener('log', (e) => {
                this._log(e.detail.message, e.detail.level);
            });

            this.session.addEventListener('track', (e) => {
                this._onTrack(e.detail);
            });

            this.session.addEventListener('datachannel', (e) => {
                this.dcHandler.handleDataChannel(e.detail.channel);
                if (!this.dcHandler._pc && this.session.pc) {
                    this.dcHandler.setPeerConnection(this.session.pc);
                }
            });

            this.dcHandler.addEventListener('cursorShape', (e) => {
                if (this.cursorRenderer) this.cursorRenderer.updateCursor(e.detail);
            });

            this.dcHandler.addEventListener('videoLayout', (e) => {
                this._onVideoLayout(e.detail);
            });

            this.dcHandler.addEventListener('controlReady', () => {
                this._log(t('log.controlReady'));
                this._sendInitialConfig();
            });

            this.dcHandler.addEventListener('eventReady', () => {
                this._log(t('log.eventReady'));
            });

            this.dcHandler.addEventListener('capabilities', (e) => {
                this.roles?.discover(e.detail.capabilities || '');
                if (this.roles?.active === 'file') this._showFileOnly('file');
                this._log(t('log.hostCaps', { caps: e.detail.capabilities || '(empty)' }));
            });

            this.dcHandler.addEventListener('hostCapabilities', (e) => {
                const { supportsSendAttentionSequence, supportsLockWorkstation, supportsFileTransfer, supportsPrivacyScreen, supportsVirtualDisplay } = e.detail;
                this._log(t('log.negotiatedCaps', { sas: supportsSendAttentionSequence, lock: supportsLockWorkstation, ft: supportsFileTransfer }));
                this._supportsVirtualDisplay = supportsVirtualDisplay;
                if (this.floatingToolbar) {
                    this.floatingToolbar.setActionSupport(
                        supportsSendAttentionSequence, supportsLockWorkstation, supportsFileTransfer, supportsPrivacyScreen, supportsVirtualDisplay);
                }
                if (supportsVirtualDisplay) {
                    this._sendVirtualDisplayCommand({ action: 'query' });
                }
            });

            this.dcHandler.addEventListener('extensionMessage', (e) => {
                if (this.roles?.accept(e.detail)) return;
                this._onExtensionMessage(e.detail);
            });

            this.dcHandler.addEventListener('fileTransferStarted', (e) => {
                this._addTransferItem(e.detail.transferId, e.detail.filename, e.detail.totalBytes);
                this._setTransferQueued(e.detail.transferId, e.detail.queued);
            });

            this.dcHandler.addEventListener('fileTransferState', (e) => {
                this._setTransferQueued(e.detail.transferId, e.detail.queued);
            });

            this.dcHandler.addEventListener('fileTransferProgress', (e) => {
                this._updateTransferProgress(e.detail.transferId, e.detail.bytesSent, e.detail.totalBytes);
            });

            this.dcHandler.addEventListener('fileTransferComplete', (e) => {
                this._updateTransferStatus(e.detail.transferId, 'complete');
                this._log(t('log.uploadComplete', { filename: e.detail.filename }));
            });

            this.dcHandler.addEventListener('fileTransferError', (e) => {
                this._updateTransferStatus(e.detail.transferId, 'error', e.detail.errorMessage);
                this._log(t('log.uploadFailed', { error: e.detail.errorMessage }));
            });

            this.dcHandler.addEventListener('fileDownloadStarted', (e) => {
                this._addTransferItem(e.detail.transferId, e.detail.filename, e.detail.totalBytes, 'download');
                this._log(t('log.downloadStarted', { filename: e.detail.filename }));
            });

            this.dcHandler.addEventListener('fileDownloadFinalizing', (e) => {
                const item = this._transferItems?.get(e.detail.transferId);
                if (item) {
                    item.querySelector('.transfer-item-pct').textContent = t('files.transfer.finalizing');
                    item.querySelector('.transfer-item-cancel').style.display = 'none';
                }
            });

            this.dcHandler.addEventListener('fileDownloadProgress', (e) => {
                this._updateTransferProgress(e.detail.transferId, e.detail.bytesReceived, e.detail.totalBytes);
            });

            this.dcHandler.addEventListener('fileDownloadComplete', (e) => {
                this._updateTransferStatus(e.detail.transferId, 'complete');
                this._log(t(e.detail.streaming ? 'log.downloadComplete' : 'files.downloadReceived',
                    { filename: e.detail.filename }));
                if (!e.detail.acknowledgementSent) this._log(t('files.downloadAckFailed'), 'warning');
                if (e.detail.blob && !e.detail.streaming) {
                    this._triggerBrowserDownload(e.detail.blob, e.detail.filename);
                }
            });

            this.dcHandler.addEventListener('fileDownloadError', (e) => {
                this._updateTransferStatus(e.detail.transferId, 'error', e.detail.errorMessage);
                this._log(t('log.downloadFailed', { error: e.detail.errorMessage }));
            });

            await this.session.connect(deviceId, accessCode, signalToken);

        } catch (error) {
            const message = error.message === 'TURN_UNAVAILABLE'
                ? t('status.reason.TURN_UNAVAILABLE') : error.message;
            this._markPhase('FAILED');
            this._log(t('log.connectFailed', { error: message }), 'error');
            this._setConnectionState('failed', message);
        }
    }

    _markPhase(phase) {
        if (!this._phases) return;
        this._phases.mark(phase);
        const details = document.getElementById('phaseDetails');
        if (details) {
            details.hidden = false;
            details.title = this._phases.summary(name => t('phase.' + name));
        }
        if (['CLOSED','FAILED','FIRST_FRAME'].includes(phase)) clearTimeout(this._frameDeadline);
        if (phase === 'FIRST_FRAME') this._receivedVideo = true;
        if (phase === 'CONNECTED' && !this._receivedVideo && this._initialRole !== 'file') {
            clearTimeout(this._frameDeadline);
            this._frameDeadline = setTimeout(() => this._markPhase('NO_FRAME'), 20000);
        }
        if (['NO_FRAME','FAILED','FIRST_FRAME'].includes(phase)) {
            const retry = document.getElementById('phaseRetry');
            if (retry) retry.hidden = !this._ordinaryCode || !this._scopeCurrent() || phase === 'FIRST_FRAME';
        }
        const status = document.getElementById('connStatus');
        if (status && !['AUTHORIZED','FAILED','CLOSED'].includes(phase)) status.textContent = t('phase.' + phase);
    }

    _onSessionStateChange(detail) {
        const { oldState, newState, reason } = detail;
        this._markPhase(newState);
        this._log(t('log.stateChange', { from: oldState, to: newState }));

        switch (newState) {
            case SessionState.CONNECTED:
                this._setConnectionState('connected', t('status.connected'));
                this._recordConnectionResult('success');
                if (this.floatingToolbar) this.floatingToolbar.setVisible(!this._isMobile);
                if (this.videoStats) this.videoStats.setPeerConnection(this.session.pc);
                this._startConnBarStats();
                break;
            case SessionState.FAILED: {
                if (reason === 'HOST_OFFLINE') {
                    this._notifyOffline(this._deviceId, this.session.signalingUrl);
                }
                // §2.15 surfaces precise reason codes from signaling:
                //   HOST_OFFLINE       — peer never came online
                //   PEER_DISCONNECTED  — peer dropped mid-session
                //   TOKEN_INVALID/AUTH_INVALID — signal_token rejected
                // Fall back to the generic "connection failed" message
                // for WebRTC/ICE-level failures that have no reason
                // code (oniceconnectionstatechange → failed etc.).
                const reasonKey = reason ? `status.reason.${reason}` : '';
                const reasonText = reasonKey ? t(reasonKey) : '';
                const failMsg = (reasonText && reasonText !== reasonKey)
                    ? reasonText
                    : t('status.failed');
                this._setConnectionState('failed', failMsg);
                this._recordConnectionResult('failed', reason || 'Connection failed');
                break;
            }
            case SessionState.CLOSED:
                this._setConnectionState('failed', t('status.closed'));
                break;
        }
    }

    _recordConnectionResult(status, errorMsg) {
        if (!this._allowHistory || this._connectionRecorded || !this._deviceId || !this._scopeCurrent()) return;
        this._connectionRecorded = true;

        if (status === 'success') {
            // The launcher might be on the wall, closed, or replaced on
            // mobile. Save here and notify the opening page to refresh its UI.
            try {
                ConnectionHistory.save(this._deviceId, this._serverUrl);
                if (window.opener && !window.opener.closed) {
                    window.opener.postMessage({
                        type: 'quickdesk-connected',
                        deviceId: this._deviceId,
                        serverUrl: this._serverUrl,
                        saved: true,
                    }, window.location.origin);
                }
            } catch { /* History is best effort even with storage disabled. */ }
        }
        // Bind the request to the token checked here, including on a 401.
        const token = userApi.getToken();
        if (!token || !this._scopeCurrent()) return;
        const duration = Math.round((Date.now() - this._connectStartTime) / 1000);
        userApi.recordConnection(this._deviceId, duration, status, errorMsg || '', token).catch(() => {});
    }

    _onTrack(detail) {
        const { track, streams } = detail;
        if (this._initialRole === 'file') { track.stop(); return; }
        const streamId = (streams && streams.length > 0) ? streams[0].id : '';
        this._log(t('log.trackReceived', { kind: track.kind, stream: streamId }));

        if (!this._receivedStreams) this._receivedStreams = new Map();

        if (track.kind === 'video' && streams && streams.length > 0) {
            this._receivedStreams.set(streams[0].id, streams[0]);
        }

        if (track.kind === 'audio') {
            this._log(t('log.audioTrack', { enabled: track.enabled, muted: track.muted, state: track.readyState }));
            this._pendingAudioTrack = track;
            return;
        }

        if (this._requestedDisplay && !this._selectedStreamId) return;

        if (track.kind === 'video' && this._selectedStreamId && streamId !== this._selectedStreamId) {
            this._log(t('log.ignoreStream', { stream: streamId }));
            return;
        }

        if (track.kind === 'video') {
            this._setupVideoPlayback(track, streams);
        }
    }

    _setupVideoPlayback(track, streams) {
        const video = document.getElementById('remoteVideo');
        if (!video) return;

        const combinedStream = new MediaStream();
        if (this._pendingAudioTrack && this._pendingAudioTrack.readyState === 'live') {
            combinedStream.addTrack(this._pendingAudioTrack);
            this._log(t('log.audioMerged'));
        }
        combinedStream.addTrack(track);
        video.srcObject = combinedStream;

        video.play().catch(e => {
            this._log(t('log.autoplayFailed', { error: e.message }), 'warning');
            video.muted = true;
            video.play().then(() => {
                this._showClickToUnmute(video);
            }).catch(() => {
                this._showClickToPlay(video);
            });
        });

        video.onloadeddata = () => {
            if (video.srcObject !== combinedStream) return;
            this._markPhase('FIRST_FRAME');
            this._log(t('log.videoResolution', { width: video.videoWidth, height: video.videoHeight }));
            document.getElementById('noVideo')?.style.setProperty('display', 'none');
            if (this.floatingToolbar) {
                this.floatingToolbar.setRemoteResolution(video.videoWidth, video.videoHeight);
            }
            this._setupInputHandlers();
        };
    }

    _showClickToUnmute(video) {
        const overlay = document.getElementById('unmuteOverlay');
        if (!overlay) return;
        overlay.textContent = t('overlay.clickToUnmute');
        overlay.style.display = 'block';
        const handler = () => {
            video.muted = false;
            overlay.style.display = 'none';
            overlay.removeEventListener('click', handler);
            document.removeEventListener('click', handler);
        };
        overlay.addEventListener('click', handler);
        document.addEventListener('click', handler, { once: true });
    }

    _showClickToPlay(video) {
        const overlay = document.getElementById('unmuteOverlay');
        if (!overlay) return;
        overlay.textContent = t('overlay.clickToPlay');
        overlay.style.display = 'block';
        const handler = () => {
            video.muted = false;
            video.play().catch(() => {});
            overlay.style.display = 'none';
            overlay.removeEventListener('click', handler);
            document.removeEventListener('click', handler);
        };
        overlay.addEventListener('click', handler);
        document.addEventListener('click', handler, { once: true });
    }

    _onVideoLayout(layout) {
        if (!Array.isArray(layout.videoTracks)) return;

        // The host prepends legacy capture/full-desktop tracks without a media
        // stream id. Only per-display tracks can be selected or rendered.
        const displays = layout.videoTracks.filter(track => track.mediaStreamId);
        this._log(t('log.videoLayout', { count: displays.length }));

        this._currentDisplayList = displays;
        if (this._requestedDisplay) {
            const wanted = this._requestedDisplay;
            const index = displays.findIndex(item => wanted.screenId != null
                ? item.screenId === wanted.screenId : item.mediaStreamId === wanted.mediaStreamId);
            if (index < 0) {
                this._selectedStreamId = null;
                this._clearDisplay(t('status.monitorMissing'));
                this.floatingToolbar?.updateDisplayList(displays, -1);
                return;
            }
            if (this._selectedStreamId !== displays[index].mediaStreamId) {
                this._selectDisplay(index);
                return;
            }
        }
        if (!displays.length) return;

        let selectedTrack = null;
        let selectedIndex = 0;

        if (this._selectedStreamId) {
            for (let i = 0; i < displays.length; i++) {
                if (displays[i].mediaStreamId === this._selectedStreamId) {
                    selectedTrack = displays[i];
                    selectedIndex = i;
                    break;
                }
            }
        }

        if (!selectedTrack) {
            if (layout.primaryScreenId !== undefined) {
                for (let i = 0; i < displays.length; i++) {
                    if (displays[i].screenId === layout.primaryScreenId) {
                        selectedTrack = displays[i];
                        selectedIndex = i;
                        break;
                    }
                }
            }
            if (!selectedTrack) {
                selectedTrack = displays[0];
                selectedIndex = 0;
            }
        }

        this._log(t('log.selectMonitor', { width: selectedTrack.width, height: selectedTrack.height }));
        this._remoteWidth = selectedTrack.width;
        this._remoteHeight = selectedTrack.height;
        this._activeDisplayIndex = selectedIndex;

        const resEl = document.getElementById('connResolution');
        if (resEl) resEl.textContent = `${selectedTrack.width}x${selectedTrack.height}`;

        if (selectedTrack.mediaStreamId) {
            this._selectedStreamId = selectedTrack.mediaStreamId;
            if (this._receivedStreams) {
                const targetStream = this._receivedStreams.get(this._selectedStreamId);
                if (targetStream) {
                    const video = document.getElementById('remoteVideo');
                    const track = targetStream.getVideoTracks()[0];
                    if (video && track && !video.srcObject?.getVideoTracks().includes(track)) {
                        this._setupVideoPlayback(track);
                    }
                }
            }
        }

        if (this.mouseHandler) {
            this.mouseHandler.setRemoteDisplay(selectedTrack.width, selectedTrack.height, selectedTrack.positionX ?? 0, selectedTrack.positionY ?? 0);
        }
        if (this.touchHandler) {
            this.touchHandler.setRemoteDisplay(selectedTrack.width, selectedTrack.height, selectedTrack.positionX ?? 0, selectedTrack.positionY ?? 0);
        }

        if (this.floatingToolbar) {
            this.floatingToolbar.updateDisplayList(displays, selectedIndex);
        }
    }

    _setupInputHandlers() {
        const video = document.getElementById('remoteVideo');
        const videoContainer = document.getElementById('videoContainer');
        if (!video || !this.dcHandler) return;

        this._cleanupInputHandlers();
        if (this.session && !this.roles?.canControl) return;

        const w = this._remoteWidth || video.videoWidth || 1920;
        const h = this._remoteHeight || video.videoHeight || 1080;
        const display = this._currentDisplayList?.find(track => track.mediaStreamId === this._selectedStreamId);

        if (this._isMobile) {
            this.touchHandler = new TouchHandler(videoContainer || video, video, this.dcHandler);
            this.touchHandler.setRemoteDisplay(w, h, display?.positionX ?? 0, display?.positionY ?? 0);
            this.touchHandler.enable();
            const dragButton = document.getElementById('btnDrag');
            this.touchHandler.onDragStateChanged = () => {
                const held = this.touchHandler?.isDragging || false;
                dragButton?.setAttribute('aria-pressed', String(held));
                dragButton?.classList.toggle('active', held);
            };
        } else {
            this.mouseHandler = new MouseHandler(video, this.dcHandler, videoContainer || video);
            this.mouseHandler.setRemoteDisplay(w, h, display?.positionX ?? 0, display?.positionY ?? 0);
            this.mouseHandler.enable();

            this.keyboardHandler = new KeyboardHandler(
                videoContainer || video, this.dcHandler, this._remoteOs);
            this.keyboardHandler.enable();
        }

        this.clipboardHandler = new ClipboardHandler(this.dcHandler);
        this.clipboardHandler.enable();

        this.cursorRenderer = new CursorRenderer(videoContainer || video);

        this._setupDragDrop(videoContainer || video);
        this._setupPasteUpload(videoContainer || video);

        if (this._isMobile) {
            this._enableMobileKeyboard();
        } else {
            (videoContainer || video).focus();
        }
    }

    _cleanupInputHandlers() {
        this._fileInputAbort?.abort();
        this._fileInputAbort = null;
        this._hideDropOverlay();
        if (this.mouseHandler) { this.mouseHandler.destroy(); this.mouseHandler = null; }
        if (this.keyboardHandler) { this.keyboardHandler.destroy(); this.keyboardHandler = null; }
        if (this.touchHandler) { this.touchHandler.destroy(); this.touchHandler = null; }
        this._mobileKeyboard?.destroy();
        this._mobileKeyboard = null;
        this._keyboardResizeCleanup?.();
        this._keyboardResizeCleanup = null;
        this._mobileKbInput = null;
        if (this.clipboardHandler) { this.clipboardHandler.destroy(); this.clipboardHandler = null; }
        if (this.cursorRenderer) { this.cursorRenderer.destroy(); this.cursorRenderer = null; }
    }

    _roleChanged(role) {
        if (['view','file','control'].includes(role)) this._markPhase('AUTHORIZED');
        const toggle = document.getElementById('sessionRole');
        if (toggle) {
            toggle.hidden = false;
            toggle.disabled = !role || role === 'denied' || role === 'file' || !!this._invite;
            toggle.textContent = t(role === 'control' ? 'role.watch' : role === 'view' ? 'role.take' :
                role === 'file' ? 'role.file' : role === 'denied' ? 'role.denied' : 'role.wait');
            toggle.title = this.roles?.supported ? t('role.confirmed') : t('role.local');
        }
        document.body.dataset.role = role || 'pending';
        if (role !== 'control') this._cleanupInputHandlers();
        if (!this.roles?.canTransfer) {
            this.fileManagerPanel?.close();
            this.dcHandler.closeFileTransfers();
        } else this.dcHandler.allowFileTransfers();
        if (this._initialRole === 'file') this._showFileOnly(role);
        if (role === 'control' && document.getElementById('remoteVideo')?.readyState >= 2) this._setupInputHandlers();
    }

    _showFileOnly(role) {
        const panel = document.getElementById('fileOnly');
        if (!panel) return;
        panel.hidden = role !== 'file';
        this.floatingToolbar?.setVisible(false);
        const transfers = this.dcHandler.supportsFileTransfer;
        document.getElementById('fileOnlyHint').textContent = t(transfers ? 'role.fileHint' : 'role.noFiles');
        const fallback = visible => {
            document.getElementById('fileOnlyUpload').hidden = !visible || !transfers;
            document.getElementById('fileOnlyDownload').hidden = !visible || !transfers;
        };
        const enabled = role === 'file' && this.dcHandler.fileBrowser.allowed;
        if (!enabled) {
            this._restrictedFiles?.close();
            this._restrictedFiles = null;
            fallback(true);
        } else if (!this._restrictedFiles) {
            fallback(false);
            this._restrictedFiles = new RestrictedFilePanel(document.getElementById('restrictedFiles'), this.dcHandler, {
                upload: folder => this._triggerFileUpload(folder),
                download: item => this._onDownloadFromHost(item),
                fallback,
            });
        }
    }

    async _switchRole() {
        if (!this.roles || this._invite) return;
        if (this.roles.canControl) this._cleanupInputHandlers();
        const role = this.roles.canControl ? 'view' : 'control';
        if (role === 'view') this._initialRole = role;
        if (await this.roles.request(role)) this._initialRole = role;
        const session = this._readCurrentAccessCode(this._deviceId);
        if (session) this._writeCurrentAccessCode(this._deviceId, session.access_code, session.remote_os);
    }

    _sendInitialConfig() {
        this.roles?.close();
        this.roles = new SessionRole(this._initialRole || 'control',
            (type, data) => this.dcHandler.sendExtensionMessage(type, data),
            role => this._roleChanged?.(role), !!this._invite || this._initialRole === 'file');
        this.dcHandler.roles = this.roles;
        this._roleChanged('');
        this.dcHandler.sendCapabilities(
            'sendAttentionSequenceAction lockWorkstationAction fileTransfer privacyScreen virtualDisplay qd-clipboard-png ' +
            (this._initialRole === 'file' ? browserCapability + ' ' + folderCapability + ' ' : '') + this.roles.capabilities);
        this.dcHandler.sendAudioControl({ enable: this._initialRole !== 'file' });
        const saved = this._preferences?.read();
        if (saved) {
            this.floatingToolbar?.restorePlayback(saved);
            for (const [setting, value] of Object.entries(saved)) this._handleSettingChange({ setting, value }, false);
        }
        if (this._initialRole === 'file') this.dcHandler.sendVideoControl({ enable: false });
        this._log(t('log.sentConfig'));
    }

    _handleToolbarAction(detail) {
        if (this.roles && !this.roles.canControl && !['disconnect', 'selectDisplay', 'fitWindow', 'toggleLogs',
            'screenshot', 'toggleAudio', 'showTransfers'].includes(detail.action) &&
            !(this.roles.canTransfer && ['uploadFile', 'downloadFile', 'fileManager'].includes(detail.action))) return;
        switch (detail.action) {
            case 'disconnect':
                this._disconnect();
                break;
            case 'fitWindow': {
                const video = document.getElementById('remoteVideo');
                if (video) video.style.objectFit = 'contain';
                break;
            }
            case 'screenshot':
                this._screenshot();
                break;
            case 'toggleLogs':
                this._toggleLogDrawer();
                break;
            case 'sendAttentionSequence':
                if (this.dcHandler) {
                    this.dcHandler.sendAction('sendAttentionSequence');
                    this._log(t('log.sentCAD'));
                }
                break;
            case 'lockWorkstation':
                if (this.dcHandler) {
                    this.dcHandler.sendAction('lockWorkstation');
                    this._log(t('log.sentLock'));
                }
                break;
            case 'enablePrivacyScreen':
                if (this.dcHandler) {
                    this.dcHandler.sendAction('enablePrivacyScreen');
                    this._log(t('log.privacyScreenEnabled'));
                }
                break;
            case 'disablePrivacyScreen':
                if (this.dcHandler) {
                    this.dcHandler.sendAction('disablePrivacyScreen');
                    this._log(t('log.privacyScreenDisabled'));
                }
                break;
            case 'uploadFile':
                this._triggerFileUpload();
                break;
            case 'downloadFile':
                this._onDownloadFromHost();
                break;
            case 'fileManager':
                this._openFileManager();
                break;
            case 'showTransfers':
                this._toggleTransferPanel();
                break;
            case 'selectDisplay':
                this._selectDisplay(detail.index);
                break;
            case 'createVirtualDisplay':
                this._sendVirtualDisplayCommand({
                    action: 'create',
                    width: detail.width,
                    height: detail.height,
                    refreshRate: detail.refreshRate,
                });
                break;
            case 'removeVirtualDisplay':
                this._sendVirtualDisplayCommand({
                    action: 'remove',
                    index: detail.index,
                });
                break;
            case 'removeAllVirtualDisplays':
                this._sendVirtualDisplayCommand({ action: 'removeAll' });
                break;
        }
    }

    // ==================== Display Switching ====================

    _clearDisplay(message) {
        const video = document.getElementById('remoteVideo');
        if (!video) return;
        this._cleanupInputHandlers();
        video.onloadeddata = null;
        video.srcObject = null;
        const placeholder = document.getElementById('noVideo');
        if (placeholder) {
            placeholder.textContent = message;
            placeholder.style.display = 'flex';
        }
    }

    _selectDisplay(index) {
        if (!this._currentDisplayList || index < 0 || index >= this._currentDisplayList.length) return;

        const track = this._currentDisplayList[index];
        if (!track.mediaStreamId) return;

        this._requestedDisplay = { mediaStreamId: track.mediaStreamId, screenId: track.screenId };
        const cached = this._readCurrentAccessCode(this._deviceId);
        if (cached) this._writeCurrentAccessCode(this._deviceId, cached.access_code, cached.remote_os);
        this._clearDisplay(t('status.monitorWaiting'));
        this._selectedStreamId = track.mediaStreamId;
        this._activeDisplayIndex = index;
        this._remoteWidth = track.width;
        this._remoteHeight = track.height;

        if (this._receivedStreams) {
            const targetStream = this._receivedStreams.get(this._selectedStreamId);
            const videoTrack = targetStream?.getVideoTracks().find(track => track.readyState !== 'ended');
            if (videoTrack) this._setupVideoPlayback(videoTrack);
        }

        if (this.mouseHandler) this.mouseHandler.setRemoteDisplay(track.width, track.height, track.positionX ?? 0, track.positionY ?? 0);
        if (this.touchHandler) this.touchHandler.setRemoteDisplay(track.width, track.height, track.positionX ?? 0, track.positionY ?? 0);

        const resEl = document.getElementById('connResolution');
        if (resEl) resEl.textContent = `${track.width}x${track.height}`;

        if (this.floatingToolbar) {
            this.floatingToolbar.updateDisplayList(this._currentDisplayList, index);
        }

        this._log(t('log.switchDisplay', { index }));
    }

    // ==================== Virtual Display ====================

    _sendVirtualDisplayCommand(command) {
        if (!this.dcHandler || !this._supportsVirtualDisplay) return;
        this.dcHandler.sendExtensionMessage('qd-virtual-display', JSON.stringify(command));
    }

    _setupSkillBridge() {
        if (this._initialRole === 'file') return;
        if (this.skillBridge) return;
        this.skillBridge = new SkillBridgeClient(
            (data) => this.dcHandler?.sendExtensionMessage('qd-skill-bridge', data),
            { idPrefix: `web-${this._deviceId || 'device'}` },
        );
        this.fileManager = new RemoteFileManager(this.skillBridge);
    }

    _updateFileManagerSupport() {
        const requiredTools = [
            'get_default_directory',
            'list_directory',
            'create_directory',
            'move_file',
            'trash_path',
            'read_file_chunk',
            'write_file_chunk',
        ];
        const supported = Boolean(
            this.skillBridge
            && requiredTools.every(tool => this.skillBridge.supportsTool(tool))
        );
        if (supported === this._supportsFileManager) return;
        this._supportsFileManager = supported;
        if (this._initialRole === 'file') this._showFileOnly(this.roles?.active);
        this.floatingToolbar?.setActionSupport(
            this.floatingToolbar._supportsSAS,
            this.floatingToolbar._supportsLock,
            this.floatingToolbar._supportsFileTransfer,
            this.floatingToolbar._supportsPrivacyScreen,
            this.floatingToolbar._supportsVirtualDisplay,
            supported,
        );
        this._log(supported
            ? t('log.fileManagerReady')
            : t('log.fileManagerUnavailable'), supported ? 'info' : 'warning');
        if (!supported) this.fileManagerPanel?.close();
    }

    _openFileManager() {
        if (this.roles && !this.roles.canTransfer) return;
        if (!this._supportsFileManager) return;
        if (!this.fileManagerPanel) {
            const container = document.getElementById('remoteContainer');
            if (!container || !this.fileManager) return;
            this.fileManagerPanel = new FileManagerPanel(container, this.fileManager);
        }
        this.fileManagerPanel.open();
    }

    _onExtensionMessage(msg) {
        if (!msg) return;
        if (msg.type === 'qd-skill-bridge') {
            let skillMessage;
            try {
                skillMessage = JSON.parse(msg.data);
            } catch {
                this._log(t('log.skillBridgeInvalidJson'), 'warning');
                return;
            }
            this.skillBridge?.handleMessage(skillMessage);
            this._updateFileManagerSupport();
            return;
        }
        if (msg.type !== 'qd-virtual-display') return;

        let state;
        try {
            state = JSON.parse(msg.data);
        } catch (e) {
            return;
        }

        const type = state.type || '';
        if (type === 'created') {
            this._log(t('log.vdCreated', { index: state.index, resolution: `${state.width}x${state.height}` }));
            this._sendVirtualDisplayCommand({ action: 'query' });
        } else if (type === 'removed') {
            this._log(t('log.vdRemoved', { index: state.index }));
            this._sendVirtualDisplayCommand({ action: 'query' });
        } else if (type === 'removedAll') {
            this._log(t('log.vdRemovedAll'));
            if (this.floatingToolbar) this.floatingToolbar.updateVirtualDisplays([]);
        } else if (type === 'state') {
            const displays = state.displays || [];
            const active = displays.filter(d => d.active);
            this._log(t('log.vdQuery', { count: active.length }));
            if (this.floatingToolbar) this.floatingToolbar.updateVirtualDisplays(displays);
        } else if (type === 'error') {
            this._log(t('log.vdError', { message: state.message || 'Unknown' }), 'warning');
        }
    }

    // ==================== File Transfer ====================

    _setupDragDrop(target) {
        if (!target) return;
        this._fileInputAbort ||= new AbortController();
        let dragCounter = 0;

        target.addEventListener('dragenter', (e) => {
            e.preventDefault();
            e.stopPropagation();
            dragCounter++;
            if (dragCounter === 1) this._showDropOverlay(target);
        }, { signal: this._fileInputAbort.signal });

        target.addEventListener('dragover', (e) => {
            e.preventDefault();
            e.stopPropagation();
        }, { signal: this._fileInputAbort.signal });

        target.addEventListener('dragleave', (e) => {
            e.preventDefault();
            e.stopPropagation();
            dragCounter--;
            if (dragCounter <= 0) {
                dragCounter = 0;
                this._hideDropOverlay(target);
            }
        }, { signal: this._fileInputAbort.signal });

        target.addEventListener('drop', (e) => {
            e.preventDefault();
            e.stopPropagation();
            dragCounter = 0;
            this._hideDropOverlay(target);
            const selection = filesFromDataTransfer(e.dataTransfer);
            if (selection.directories) this._uploadFolders(e.dataTransfer);
            this._uploadFiles(selection.files);
        }, { signal: this._fileInputAbort.signal });
    }

    _showDropOverlay(target) {
        if (this._dropOverlay) return;
        const overlay = document.createElement('div');
        overlay.className = 'drop-overlay';
        overlay.innerHTML = `<div class="drop-overlay-content">
            <div class="drop-icon">📤</div>
            <div class="drop-text">${t('drop.text')}</div>
        </div>`;
        target.style.position = 'relative';
        target.appendChild(overlay);
        this._dropOverlay = overlay;
    }

    _hideDropOverlay(target) {
        if (this._dropOverlay) {
            this._dropOverlay.remove();
            this._dropOverlay = null;
        }
    }

    async _uploadFolders(transfer) {
        const signal = this._fileInputAbort.signal;
        const dirs = [...transfer.items].map(item => item.webkitGetAsEntry?.()).filter(entry => entry?.isDirectory);
        for (const dir of dirs) {
            try {
                const file = await archiveFolder(dir, signal);
                if (!signal.aborted) this._uploadFiles([file]);
            } catch { this._log(t('files.folderUnsupported'), 'warning'); }
        }
    }

    _uploadFiles(fileList, destination = null) {
        if (!this.dcHandler || !fileList || fileList.length === 0) return;
        for (const file of fileList) {
            if (file.webkitRelativePath) {
                this._log(t('files.folderUnsupported'), 'warning');
                continue;
            }
            const id = this.dcHandler.startFileUpload(file, destination);
            if (id) this._log(t('log.uploadingFile', { name: file.name, size: file.size }));
            else this._log(t('files.transferUnavailable'), 'warning');
        }
        this._showTransferPanel();
    }

    _setupPasteUpload(target) {
        if (!target) return;
        this._fileInputAbort ||= new AbortController();
        target.addEventListener('paste', (e) => {
            if (e.defaultPrevented || e.target.isContentEditable ||
                e.target.closest?.('input, textarea, [contenteditable]:not([contenteditable="false"])')) return;
            const selection = filesFromDataTransfer(e.clipboardData);
            if (selection.files.length === 1 && selection.files[0].type === 'image/png' && this.dcHandler?.supportsPNG &&
                this.clipboardHandler && this.keyboardHandler && selection.files[0].size <= 4 * 1024 * 1024) {
                e.preventDefault();
                e.stopPropagation();
                const paste = this.keyboardHandler.capturePaste();
                this.clipboardHandler.syncPNG(selection.files[0]).then(sent => {
                    if (sent) paste();
                    else this._log(t('files.transferUnavailable'), 'warning');
                }).catch(() => this._log(t('files.transferUnavailable'), 'warning'));
                return;
            }
            if (selection.files.length || selection.directories) {
                e.preventDefault();
                e.stopPropagation();
                this.keyboardHandler?.consumeBrowserPaste();
                if (selection.directories) this._uploadFolders(e.clipboardData);
                this._uploadFiles(selection.files);
            } else if (this.keyboardHandler) {
                // Use event-provided text (no new permission request) before the
                // existing remote Ctrl+V action. Input widgets were excluded above.
                if (Array.from(e.clipboardData?.types || []).includes('text/plain'))
                    this.clipboardHandler?.syncText(e.clipboardData.getData('text/plain'));
                if (this.keyboardHandler.forwardBrowserPaste()) {
                    e.preventDefault();
                    e.stopPropagation();
                }
            }
        }, { signal: this._fileInputAbort.signal });
    }

    async _onDownloadFromHost(selection = null) {
        if (!this.dcHandler) return;
        const handler = this.dcHandler;

        let fileHandle = null;
        if (window.showSaveFilePicker) {
            try {
                fileHandle = await window.showSaveFilePicker({
                    suggestedName: selection ? selection.name + (selection.isDirectory ? '.zip' : '') : 'download',
                });
            } catch (err) {
                if (err.name === 'AbortError') {
                    this._log(t('log.downloadCancelled'));
                    return;
                }
                this._log(t('log.savePickerError', { error: err.message }), 'warning');
            }
        }

        if (handler !== this.dcHandler || !handler.startFileDownload(fileHandle, selection)) {
            this._log(t('files.transferUnavailable'), 'warning');
            return;
        }
        this._log(fileHandle
            ? t('log.downloadStreaming')
            : t('log.downloadBuffered'));
    }

    _triggerFileUpload(destination = null) {
        const input = document.createElement('input');
        input.type = 'file';
        input.multiple = true;
        input.style.display = 'none';
        const handler = this.dcHandler;
        input.addEventListener('cancel', () => input.remove());
        input.addEventListener('change', () => {
            if (handler !== this.dcHandler) { input.remove(); return; }
            this._uploadFiles(input.files, destination);
            input.remove();
        });
        document.body.appendChild(input);
        input.click();
    }

    // ==================== Transfer Panel ====================

    _ensureTransferPanel() {
        if (this._transferPanel) return;

        const panel = document.createElement('div');
        panel.className = 'transfer-panel';
        panel.innerHTML = `
            <div class="transfer-panel-header">
                <span class="transfer-panel-title">File Transfers</span>
                <span class="transfer-panel-close" title="Close">&times;</span>
            </div>
            <div class="transfer-panel-list"></div>
            <div class="transfer-panel-footer">
                <button class="transfer-panel-clear">Clear Completed</button>
            </div>
        `;
        panel.style.display = 'none';

        panel.querySelector('.transfer-panel-close').addEventListener('click', () => {
            this._hideTransferPanel();
        });
        panel.querySelector('.transfer-panel-clear').addEventListener('click', () => {
            this._clearCompletedTransfers();
        });

        const container = document.getElementById('remoteContainer') || document.body;
        container.appendChild(panel);
        this._transferPanel = panel;
        this._transferItems = new Map();
    }

    _showTransferPanel() {
        this._ensureTransferPanel();
        this._transferPanel.style.display = 'flex';
    }

    _hideTransferPanel() {
        if (this._transferPanel) {
            this._transferPanel.style.display = 'none';
        }
    }

    _toggleTransferPanel() {
        this._ensureTransferPanel();
        if (this._transferPanel.style.display === 'none') {
            this._showTransferPanel();
        } else {
            this._hideTransferPanel();
        }
    }

    _addTransferItem(transferId, filename, totalBytes, direction = 'upload') {
        this._ensureTransferPanel();
        const existing = this._transferItems.get(transferId);
        if (existing) {
            const name = existing.querySelector('.transfer-item-name');
            name.textContent = filename;
            name.title = filename;
            return;
        }
        const list = this._transferPanel.querySelector('.transfer-panel-list');
        const item = document.createElement('div');
        item.className = 'transfer-item';
        item.dataset.transferId = transferId;
        item.dataset.direction = direction;
        const dirIcon = direction === 'download' ? '📥' : '📤';
        item.innerHTML = `
            <div class="transfer-item-row">
                <span class="transfer-item-icon">${dirIcon}</span>
                <span class="transfer-item-name"></span>
                <span class="transfer-item-pct">0%</span>
                <span class="transfer-item-cancel" title="Cancel">&times;</span>
            </div>
            <div class="transfer-item-bar"><div class="transfer-item-fill"></div></div>
        `;
        const nameElement = item.querySelector('.transfer-item-name');
        nameElement.textContent = filename;
        nameElement.title = filename;
        const handler = this.dcHandler;
        item.querySelector('.transfer-item-cancel').addEventListener('click', () => {
            if (handler) {
                if (direction === 'download') {
                    handler.cancelFileDownload(transferId);
                } else {
                    handler.cancelFileUpload(transferId);
                }
            }
        });
        list.appendChild(item);
        this._transferItems.set(transferId, item);
        this._updateActiveCount();
        this._showTransferPanel();
    }

    _setTransferQueued(transferId, queued) {
        const item = this._transferItems?.get(transferId);
        if (item) item.querySelector('.transfer-item-pct').textContent =
            queued ? t('files.transfer.queued') : '0%';
    }

    _updateTransferProgress(transferId, bytesSent, totalBytes) {
        const item = this._transferItems?.get(transferId);
        if (!item || item.dataset.terminal === 'true') return;
        const pct = totalBytes > 0 ? Math.min(100, Math.round(bytesSent / totalBytes * 100)) : 0;
        const pctEl = item.querySelector('.transfer-item-pct');
        if (pctEl) pctEl.textContent = `${pct}%`;
        const fill = item.querySelector('.transfer-item-fill');
        if (fill) fill.style.width = `${pct}%`;
    }

    _updateTransferStatus(transferId, status, errorMessage) {
        const item = this._transferItems?.get(transferId);
        if (!item || item.dataset.terminal === 'true') return;
        item.dataset.terminal = 'true';

        const pctEl = item.querySelector('.transfer-item-pct');
        const cancelEl = item.querySelector('.transfer-item-cancel');
        const fill = item.querySelector('.transfer-item-fill');
        const iconEl = item.querySelector('.transfer-item-icon');

        if (status === 'complete') {
            if (pctEl) pctEl.textContent = '✅';
            if (cancelEl) cancelEl.style.display = 'none';
            if (fill) { fill.style.width = '100%'; fill.classList.add('complete'); }
            if (iconEl) iconEl.textContent = '✅';
            item.classList.add('transfer-complete');
        } else {
            const msg = errorMessage || 'Failed';
            if (pctEl) pctEl.textContent = '❌';
            if (cancelEl) cancelEl.style.display = 'none';
            if (fill) fill.classList.add('error');
            if (iconEl) iconEl.textContent = '❌';
            item.classList.add('transfer-error');
            const errEl = document.createElement('div');
            errEl.className = 'transfer-item-error';
            errEl.textContent = msg;
            item.appendChild(errEl);
        }
        this._updateActiveCount();
    }

    _clearCompletedTransfers() {
        if (!this._transferItems) return;
        for (const [id, item] of this._transferItems) {
            if (item.classList.contains('transfer-complete') || item.classList.contains('transfer-error')) {
                item.remove();
                this._transferItems.delete(id);
            }
        }
        this._updateActiveCount();
    }

    _updateActiveCount() {
        if (!this._transferItems || !this.floatingToolbar) return;
        let count = 0;
        for (const [, item] of this._transferItems) {
            if (!item.classList.contains('transfer-complete') && !item.classList.contains('transfer-error')) {
                count++;
            }
        }
        this.floatingToolbar.updateTransferCount(count);
    }

    _triggerBrowserDownload(blob, filename) {
        const url = URL.createObjectURL(blob);
        const a = document.createElement('a');
        a.href = url;
        a.download = filename;
        a.style.display = 'none';
        document.body.appendChild(a);
        a.click();
        setTimeout(() => {
            document.body.removeChild(a);
            URL.revokeObjectURL(url);
        }, 100);
    }

    _handleSettingChange(detail, remember = true) {
        if (!this.dcHandler) return;
        if (remember) this._preferences?.save(detail.setting, detail.value);

        switch (detail.setting) {
            case 'framerate':
                this.dcHandler.sendVideoControl({ enable: true, targetFramerate: detail.value });
                this._log(t('log.targetFps', { fps: detail.value }));
                break;
            case 'framerateBoost': {
                const boostConfig = {
                    off: { enabled: false },
                    office: { enabled: true, captureIntervalMs: 30, boostDurationMs: 300 },
                    gaming: { enabled: true, captureIntervalMs: 15, boostDurationMs: 500 },
                };
                this.dcHandler.sendVideoControl({
                    framerateBoost: boostConfig[detail.value] || { enabled: false },
                });
                this._log(t('log.boostMode', { mode: detail.value }));
                break;
            }
            case 'bitrate':
                this.dcHandler.sendPeerConnectionParameters({
                    preferredMinBitrateBps: detail.value,
                });
                this._log(t('log.minBitrate', {
                    bitrate: detail.value === 0 ? t('menu.automatic') : `${detail.value / 1048576} Mibit/s`,
                }));
                break;
            case 'resolution': {
                let width, height;
                if (detail.value === 'original') {
                    if (this.floatingToolbar?._originalWidth > 0) {
                        width = this.floatingToolbar._originalWidth;
                        height = this.floatingToolbar._originalHeight;
                    } else return;
                } else {
                    const parts = detail.value.split('x');
                    width = parseInt(parts[0]);
                    height = parseInt(parts[1]);
                }
                this.dcHandler.sendClientResolution({ widthPixels: width, heightPixels: height, xDpi: 96, yDpi: 96 });
                this._log(t('log.resolution', { width, height }));
                break;
            }
            case 'audio':
                this.dcHandler.sendAudioControl({ enable: detail.value });
                this._log(t('log.audioToggle', { state: detail.value ? t('log.audioOn') : t('log.audioOff') }));
                break;
            case 'stats':
                if (this.videoStats) {
                    detail.value ? this.videoStats.show() : this.videoStats.hide();
                }
                break;
        }
    }

    _screenshot() {
        const video = document.getElementById('remoteVideo');
        if (!video || !video.videoWidth) {
            this._log(t('log.noVideoScreenshot'), 'warning');
            return;
        }
        const canvas = document.createElement('canvas');
        canvas.width = video.videoWidth;
        canvas.height = video.videoHeight;
        canvas.getContext('2d').drawImage(video, 0, 0);
        canvas.toBlob((blob) => {
            const url = URL.createObjectURL(blob);
            const a = document.createElement('a');
            a.href = url;
            a.download = `quickdesk_screenshot_${Date.now()}.png`;
            a.click();
            URL.revokeObjectURL(url);
            this._log(t('log.screenshotSaved'));
        }, 'image/png');
    }

    _disconnect() {
        this.skillBridge?.close();
        // Release held input while the event data channel is still writable.
        this._cleanupInputHandlers();
        this.roles?.close();
        if (this.session) {
            this.session.disconnect();
        }
        this._setConnectionState('failed', t('status.disconnected'));
        setTimeout(() => {
            if (this._isMobile) {
                if (window.history.length > 1) {
                    window.history.back();
                } else {
                    window.location.href = 'index.html';
                }
            } else {
                window.close();
            }
        }, 500);
    }

    _setConnectionState(state, text) {
        if (state === 'failed') {
            this._restrictedFiles?.close();
            this._restrictedFiles = null;
            this.dcHandler?.closeFileTransfers();
        }
        const dot = document.getElementById('connDot');
        const statusEl = document.getElementById('connStatus');
        if (dot) {
            dot.className = 'conn-dot';
            if (state === 'connected') dot.classList.add('connected');
            else if (state === 'failed') dot.classList.add('failed');
        }
        if (statusEl) statusEl.textContent = text;
        if (state !== 'connected') {
            this._stopConnBarStats();
            const routeEl = document.getElementById('connRoute');
            const pingEl = document.getElementById('connPing');
            if (routeEl) routeEl.style.display = 'none';
            if (pingEl) pingEl.style.display = 'none';
        }
    }

    _startConnBarStats() {
        if (this._connBarInterval) return;
        this._connBarInterval = setInterval(() => this._updateConnBarStats(), 2000);
        this._updateConnBarStats();
    }

    _stopConnBarStats() {
        if (this._connBarInterval) {
            clearInterval(this._connBarInterval);
            this._connBarInterval = null;
        }
    }

    async _updateConnBarStats() {
        if (!this.session?.pc || this.session.pc.connectionState === 'closed') return;
        try {
            const stats = await this.session.pc.getStats();
            let rtt = 0;
            let localId = null;
            let remoteId = null;

            stats.forEach(report => {
                if (report.type === 'candidate-pair' && report.state === 'succeeded') {
                    if (!localId || report.nominated) {
                        rtt = Math.round((report.currentRoundTripTime || 0) * 1000);
                        localId = report.localCandidateId;
                        remoteId = report.remoteCandidateId;
                    }
                }
            });

            let localType = '';
            let remoteType = '';
            if (localId) {
                const lc = stats.get(localId);
                if (lc) localType = lc.candidateType || '';
            }
            if (remoteId) {
                const rc = stats.get(remoteId);
                if (rc) remoteType = rc.candidateType || '';
            }

            // Route type
            const routeEl = document.getElementById('connRoute');
            const routeDot = document.getElementById('connRouteDot');
            const routeLabel = document.getElementById('connRouteLabel');
            if (routeEl && localType) {
                let label, color;
                if (localType === 'relay' || remoteType === 'relay') {
                    label = 'Relay'; color = '#FFA726';
                } else if (localType === 'srflx' || localType === 'prflx' ||
                           remoteType === 'srflx' || remoteType === 'prflx') {
                    label = 'STUN'; color = '#66BB6A';
                } else {
                    label = 'P2P'; color = '#66BB6A';
                }
                routeDot.style.background = color;
                routeLabel.textContent = label;
                routeEl.style.display = 'inline-flex';
            }

            // Ping
            const pingEl = document.getElementById('connPing');
            const pingDot = document.getElementById('connPingDot');
            const pingValue = document.getElementById('connPingValue');
            if (pingEl && rtt > 0) {
                const pingColor = rtt < 50 ? '#4caf50' : rtt < 100 ? '#ffc107' : '#f44336';
                pingDot.style.background = pingColor;
                pingValue.textContent = rtt + ' ms';
                pingEl.style.display = 'inline-flex';
            }
        } catch (e) {
            // ignore
        }
    }

    _initLogDrawer() {
        document.getElementById('logCloseBtn')?.addEventListener('click', () => this._toggleLogDrawer(false));
        document.getElementById('logClearBtn')?.addEventListener('click', () => {
            const container = document.getElementById('logContainer');
            if (container) container.innerHTML = '';
        });
    }

    _toggleLogDrawer(forceState) {
        const drawer = document.getElementById('logDrawer');
        if (!drawer) return;
        const open = forceState !== undefined ? forceState : !drawer.classList.contains('open');
        drawer.classList.toggle('open', open);
        if (open) {
            const container = document.getElementById('logContainer');
            if (container) container.scrollTop = container.scrollHeight;
        }
    }

    _setupMobileToolbar() {
        const toolbar = document.getElementById('mobileToolbar');
        if (!toolbar) return;
        toolbar.style.display = 'block';

        document.getElementById('btnMobileSettings')?.addEventListener('click', event => {
            event.stopPropagation();
            this.floatingToolbar?.showMenuFrom(event.currentTarget);
        });
        const more = document.getElementById('mobileMoreMenu');
        const moreButton = document.getElementById('btnMobileMore');
        moreButton?.addEventListener('click', () => {
            more.hidden = !more.hidden;
            moreButton.setAttribute('aria-expanded', String(!more.hidden));
        });
        const keyInput = document.getElementById('mobileKeyInput');

        const keyboardButton = document.getElementById('btnKeyboard');
        keyboardButton?.setAttribute('aria-pressed', 'false');
        keyboardButton?.addEventListener('pointerdown', e => e.preventDefault());
        const keyRow = document.getElementById('mobileKeyRow');
        document.getElementById('btnHideKeyboard')?.addEventListener('click', () => keyInput?.blur());
        keyInput?.addEventListener('focus', () => {
            this.touchHandler?.setKeyboardMode(true);
            document.body.classList.add('mobile-input-active');
            if (this._isMobile) this.floatingToolbar?.setVisible(false);
            keyboardButton?.setAttribute('aria-pressed', 'true');
            if (keyRow) keyRow.hidden = false;
        });
        keyInput?.addEventListener('blur', () => {
            this.touchHandler?.setKeyboardMode(false);
            document.body.classList.remove('mobile-input-active');
            keyboardButton?.setAttribute('aria-pressed', 'false');
            if (keyRow) keyRow.hidden = true;
        });
        keyRow?.querySelectorAll('[data-remote-key]').forEach(button => {
            button.addEventListener('pointerdown', event => event.preventDefault());
            button.addEventListener('click', () => {
                if (!this._mobileKeyboard || this._mobileKeyboard.composing) return;
                this._mobileKeyboard.flush();
                this._mobileKeyboard.sendKey(Number(button.dataset.remoteKey));
            });
        });
        keyboardButton?.addEventListener('click', () => {
            if (!keyInput) return;
            if (document.activeElement === keyInput) { keyInput.blur(); return; }
            keyInput.style.pointerEvents = 'auto';
            keyInput.focus();
            keyInput.style.pointerEvents = 'none';
        });

        document.getElementById('btnLeftClick')?.addEventListener('click', () => {
            this.touchHandler?.click(MouseButton.BUTTON_LEFT);
        });
        document.getElementById('btnDrag')?.addEventListener('click', () => {
            this.touchHandler?.toggleDrag();
        });
        document.getElementById('btnRightClick')?.addEventListener('click', () => {
            this.touchHandler?.click(MouseButton.BUTTON_RIGHT);
        });

        const help = document.getElementById('mobileGestureHelp');
        const helpButton = document.getElementById('btnGestureHelp');
        helpButton?.addEventListener('click', () => {
            help.hidden = !help.hidden;
            helpButton.setAttribute('aria-expanded', String(!help.hidden));
        });
        document.getElementById('btnLogs')?.addEventListener('click', () => {
            this._toggleLogDrawer();
        });

        document.getElementById('btnZoomReset')?.addEventListener('click', () => {
            if (this.touchHandler) this.touchHandler.resetZoom();
        });

        document.getElementById('btnFullscreen')?.addEventListener('click', () => {
            if (document.fullscreenElement) {
                document.exitFullscreen();
            } else {
                document.documentElement.requestFullscreen?.();
            }
        });

        document.getElementById('btnDisconnect')?.addEventListener('click', () => {
            this._disconnect();
        });
    }

    _enableMobileKeyboard() {
        const keyInput = document.getElementById('mobileKeyInput');
        if (!keyInput || !this.dcHandler || this._mobileKbInput) return;
        this._mobileKbInput = keyInput;
        this._mobileKeyboard = new MobileKeyboard(keyInput, this.dcHandler);
        this._setupKeyboardResize();
    }

    _setupKeyboardResize() {
        this._keyboardResizeCleanup?.();
        const vv = window.visualViewport;
        if (!vv) return;
        let frame;
        const resize = () => {
            document.body.style.height = `${vv.height}px`;
            cancelAnimationFrame(frame);
            frame = requestAnimationFrame(() => {
                window.scrollTo(0, 0);
                this.touchHandler?._autoPanToFollow();
            });
        };
        vv.addEventListener('resize', resize);
        resize();
        this._keyboardResizeCleanup = () => {
            vv.removeEventListener('resize', resize);
            cancelAnimationFrame(frame);
            document.body.style.height = '';
        };
    }

    // ==================== Session recording ====================
    //
    // Phase 1 records on the controller: the decoded remote stream is already
    // attached to #remoteVideo, so MediaRecorder can capture exactly what the
    // operator sees without touching the remoting engine. Uploading the result
    // creates a `session_recordings` row and then posts the bytes, which is the
    // same pair of calls a native recorder would make.

    _recordingApiBase() {
        let base = (this._serverUrl || '').replace(/\/+$/, '');
        if (base.startsWith('wss://')) base = base.replace(/^wss:\/\//, 'https://');
        else if (base.startsWith('ws://')) base = base.replace(/^ws:\/\//, 'http://');
        return base;
    }

    _recordingAccessToken() {
        const token = userApi.getToken();
        return this._scopeCurrent() ? token : '';
    }

    _pickRecordingMime() {
        // Chrome 126+ can mux MP4 (H.264) directly; WebM is the fallback.
        const candidates = [
            'video/mp4;codecs=avc1.42E01E',
            'video/mp4',
            'video/webm;codecs=vp9',
            'video/webm;codecs=vp8',
            'video/webm',
        ];
        for (const type of candidates) {
            if (typeof MediaRecorder !== 'undefined' && MediaRecorder.isTypeSupported(type)) return type;
        }
        return '';
    }

    startRecording() {
        if (this._lanClientId) return false;
        if (this._recorder) return true;
        const video = document.getElementById('remoteVideo');
        const stream = video && video.srcObject;
        if (!stream) {
            this._log(t('log.recordNoStream'), 'error');
            return false;
        }
        const mimeType = this._pickRecordingMime();
        if (!mimeType) {
            this._log(t('log.recordUnsupported'), 'error');
            return false;
        }
        this._recordChunks = [];
        try {
            this._recorder = new MediaRecorder(stream, { mimeType, videoBitsPerSecond: 4_000_000 });
        } catch (err) {
            this._log(`record: ${err.message}`, 'error');
            this._recorder = null;
            return false;
        }
        this._recorder.ondataavailable = (e) => {
            if (e.data && e.data.size > 0) this._recordChunks.push(e.data);
        };
        // Grab the poster now, while the element still holds a live frame.
        // Capturing at stop time would be unreliable: the decoder may have been
        // torn down and the canvas would come back blank.
        this._recordPoster = this._captureRecordingPoster();
        this._recorder.start(1000);
        this._recordStartedAt = Date.now();
        this._setRecordButtonState(true);
        this._log(t('log.recordStarted'));
        return true;
    }

    // A preview is a thumbnail, not a screenshot: cap the long edge so a 4K
    // session does not produce a 4K preview that must be re-encoded on every
    // recordings-list render.
    _captureRecordingPoster() {
        const video = document.getElementById('remoteVideo');
        if (!video || !video.videoWidth || !video.videoHeight) return Promise.resolve(null);
        const scale = Math.min(1, 640 / Math.max(video.videoWidth, video.videoHeight));
        const canvas = document.createElement('canvas');
        canvas.width = Math.max(1, Math.round(video.videoWidth * scale));
        canvas.height = Math.max(1, Math.round(video.videoHeight * scale));
        const ctx = canvas.getContext('2d');
        if (!ctx) return Promise.resolve(null);
        try {
            ctx.drawImage(video, 0, 0, canvas.width, canvas.height);
        } catch (err) {
            console.warn('[RemoteDesktop] poster capture failed', err);
            return Promise.resolve(null);
        }
        return new Promise((resolve) => {
            try {
                canvas.toBlob((blob) => resolve(blob), 'image/jpeg', 0.82);
            } catch (err) {
                console.warn('[RemoteDesktop] poster encode failed', err);
                resolve(null);
            }
        });
    }

    async stopRecording() {
        const recorder = this._recorder;
        if (!recorder) return null;
        const stopped = new Promise((resolve) => { recorder.onstop = resolve; });
        recorder.stop();
        await stopped;
        const mimeType = recorder.mimeType || 'video/webm';
        const blob = new Blob(this._recordChunks, { type: mimeType });
        const durationMs = Date.now() - this._recordStartedAt;
        const poster = this._recordPoster;
        this._recorder = null;
        this._recordChunks = [];
        this._recordPoster = null;
        this._setRecordButtonState(false);
        this._log(t('log.recordStopped', { seconds: Math.round(durationMs / 1000), kb: Math.round(blob.size / 1024) }));
        return { blob, mimeType, durationMs, poster };
    }

    async toggleRecording() {
        if (this._recorder) {
            const result = await this.stopRecording();
            if (result && result.blob.size > 0) {
                await this._uploadRecording(result);
            } else if (result) {
                this._log(t('log.recordEmpty'), 'error');
            }
            return;
        }
        this.startRecording();
    }

    async _uploadRecording({ blob, mimeType, durationMs, poster }) {
        const token = this._recordingAccessToken();
        const base = this._recordingApiBase();
        if (!token || !base) {
            this._log(t('log.recordNoSession'), 'error');
            return null;
        }
        const deviceId = new URLSearchParams(window.location.search).get('device') || '';
        const startedAt = new Date(Date.now() - durationMs).toISOString();
        const endedAt = new Date().toISOString();
        const ext = mimeType.includes('mp4') ? 'mp4' : 'webm';
        const headers = { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` };
        // Tracked outside the try so the catch can repair the index when the
        // upload dies at the transport layer (an aborted fetch throws instead
        // of resolving with a non-2xx status).
        let rowId = null;
        try {
            const created = await fetch(`${base}/v1/me/recordings`, {
                method: 'POST',
                headers,
                body: JSON.stringify({
                    device_id: deviceId,
                    device_name: '',
                    session_id: `web-${Date.now()}`,
                    // Starts as "recording": the upload below decides whether it
                    // becomes "completed" (server flips it) or "failed".
                    status: 'recording',
                    format: ext,
                    duration_seconds: Math.max(1, Math.round(durationMs / 1000)),
                    started_at: startedAt,
                    ended_at: endedAt,
                }),
            });
            if (!created.ok) throw new Error(`create failed: HTTP ${created.status}`);
            const row = await created.json();
            rowId = row.id;

            const uploaded = await this._postWithRetry(
                `${base}/v1/me/recordings/${row.id}/artifact`,
                token,
                () => {
                    const form = new FormData();
                    form.append('file', blob, `recording.${ext}`);
                    return form;
                },
                'artifact',
            );
            const saved = await uploaded.json();
            this._log(t('log.recordUploaded', { id: saved.id, kb: Math.round((saved.size_bytes || 0) / 1024) }));
            // Best effort from here down: the recording is already stored, so a
            // missing preview is a cosmetic loss, not a failed capture.
            await this._uploadThumbnail(row.id, token, base, poster);
            return saved;
        } catch (err) {
            if (rowId) await this._markRecordingFailed(rowId, token, base);
            this._log(t('log.recordUploadFailed', { error: err.message }), 'error');
            return null;
        }
    }

    // POST a multipart body, retrying only what a retry can fix: transport
    // failures and 5xx/429. A 4xx is the server rejecting this payload, so the
    // loop stops immediately instead of hammering it.
    async _postWithRetry(url, token, makeBody, label) {
        const backoffMs = [0, 800, 2000, 5000];
        let lastError = null;
        for (let attempt = 0; attempt < backoffMs.length; attempt++) {
            if (backoffMs[attempt] > 0) {
                await new Promise((resolve) => setTimeout(resolve, backoffMs[attempt]));
                this._log(t('log.recordRetry', { label, attempt: attempt + 1 }));
            }
            let response;
            try {
                response = await fetch(url, {
                    method: 'POST',
                    headers: { Authorization: `Bearer ${token}` },
                    body: makeBody(),
                });
            } catch (err) {
                lastError = err;
                continue;
            }
            if (response.ok) return response;
            lastError = new Error(`${label} upload failed: HTTP ${response.status}`);
            if (response.status < 500 && response.status !== 429) throw lastError;
        }
        throw lastError || new Error(`${label} upload failed`);
    }

    async _uploadThumbnail(recordingId, token, base, posterPromise) {
        try {
            let poster = null;
            try {
                poster = await posterPromise;
            } catch {
                poster = null;
            }
            if (!poster || poster.size === 0) return false;
            await this._postWithRetry(
                `${base}/v1/me/recordings/${recordingId}/thumbnail`,
                token,
                () => {
                    const form = new FormData();
                    form.append('file', poster, 'thumb.jpg');
                    return form;
                },
                'thumbnail',
            );
            return true;
        } catch (err) {
            this._log(t('log.recordThumbFailed', { error: err.message }), 'error');
            return false;
        }
    }

    // Keep the index honest when the bytes never landed: a row that claims
    // "recording" forever is worse than an explicit failure.
    async _markRecordingFailed(recordingId, token, base) {
        try {
            await fetch(`${base}/v1/me/recordings/${recordingId}`, {
                method: 'PATCH',
                headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
                body: JSON.stringify({ status: 'failed' }),
            });
        } catch { /* the failure is already reported to the user */ }
    }

    _setRecordButtonState(recording) {
        const button = document.getElementById('btnRecord');
        if (!button) return;
        button.classList.toggle('recording', !!recording);
        button.textContent = recording ? '■' : '●';
        button.title = recording ? t('remote.stopRecording') : t('remote.startRecording');
    }

    _log(message, level = 'info') {
        const container = document.getElementById('logContainer');
        if (container) {
            const time = new Date().toLocaleTimeString();
            const entry = document.createElement('div');
            entry.className = `log-entry log-${level}`;
            const timeElement = document.createElement('span');
            timeElement.className = 'log-time';
            timeElement.textContent = '[' + time + ']';
            entry.append(timeElement, document.createTextNode(' ' + message));
            container.appendChild(entry);
            container.scrollTop = container.scrollHeight;
            while (container.children.length > 500) {
                container.removeChild(container.firstChild);
            }
        }
        console.log(`[RemoteDesktop] ${message}`);
    }
}

document.addEventListener('DOMContentLoaded', () => {
    const app = new RemoteDesktopApp();
    app.init();
    window.remoteDesktopApp = app;

    const recordButton = document.getElementById('btnRecord');
    if (recordButton) {
        recordButton.addEventListener('click', () => {
            app.toggleRecording();
        });
        app._setRecordButtonState(false);
    }
});
