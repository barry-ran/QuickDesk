/**
 * i18n.js - Lightweight internationalization module
 *
 * Supports zh-CN and en-US with auto-detection and localStorage persistence.
 */

const STORAGE_KEY = 'quickdesk_lang';

const zh = {
    'files.transfer.finalizing': '正在保存',
    'files.downloadReceived': '已接收 {filename}；已请求浏览器下载，保存结果请查看浏览器',
    'files.downloadAckFailed': '文件已在本地接收/保存，但远端确认未发送成功',
    'files.folderUnsupported': '暂不支持文件夹，请选择普通文件',
    'files.transferUnavailable': '文件传输不可用、队列已满或文件无效',
    'files.transfer.queued': '排队中',
    // ========== index.html ==========
    'app.title': 'QuickDesk Web Client',
    'nav.remote': '远程控制',
    'nav.settings': '设置',
    'nav.about': '关于',
    'version.label': 'Web Client v1.0.0',

    // Remote page
    'remote.title': '远程控制',
    'connect.title': '连接远程设备',
    'connect.server': '信令服务器',
    'connect.deviceId': '设备 ID',
    'connect.deviceId.placeholder': '请输入远程设备 ID',
    'connect.accessCode': '访问码',
    'connect.accessCode.placeholder': '请输入访问码',
    'connect.button': '连接',
    'connect.inputRequired': '请输入设备 ID 和访问码',
    'connect.connecting': '正在连接 {deviceId}...',

    // History
    'history.title': '历史连接',
    'history.empty': '暂无历史连接记录',
    'history.deleted': '已删除历史记录',
    'history.connectCount': '连接 {count} 次',
    'history.fill': '填充',
    'history.delete': '删除',

    // Time
    'time.justNow': '刚刚',
    'time.minutesAgo': '{n} 分钟前',
    'time.hoursAgo': '{n} 小时前',
    'time.daysAgo': '{n} 天前',

    // Settings
    'settings.title': '设置',
    'settings.network': '网络设置',
    'settings.signalingServer': '信令服务器',
    'settings.signalingServerDesc': '设置默认的信令服务器地址，用于 WebRTC 连接协商。',
    'settings.signalingServer.placeholder': 'wss://qdsignaling.quickcoder.cc',
    'settings.signalingServerSaved': '信令服务器地址已保存',
    'settings.video': '视频设置',
    'settings.videoCodec': '首选视频编码器',
    'settings.videoCodecDesc': '选择远程连接使用的视频编码器，实际使用取决于主机端支持情况。',
    'settings.codecChanged': '视频编码器已设置为 {codec}，下次连接时生效',

    // About
    'about.title': '关于',
    'about.desc': '首款 AI 原生远程桌面。内置 MCP Server，让任何 AI Agent 都能查看和操控远程电脑。底层基于 Chromium Remoting 技术，经过 Google 十余年打磨，性能、安全性和稳定性达到工业级水准。',
    'about.links': '链接',
    'about.sourceCode': '源代码',
    'about.basedOn': '基于 Chromium Remoting',
    'about.license': '开源协议',
    'about.licenseDesc': 'QuickDesk 采用 MIT License 开源协议。其中 quickdesk-remoting 组件基于 Chromium，采用 BSD 3-Clause License 开源协议。',

    // ========== remote.html ==========
    'remote.connecting': '连接中...',
    'remote.waitingVideo': '等待视频流...',
    'remote.clickToUnmute': '点击任意位置开启声音',
    'remote.clickToPlay': '点击任意位置开始播放',
    'remote.logs': 'Logs',
    'remote.clear': 'Clear',
    'remote.startRecording': '开始录制本次会话',
    'remote.stopRecording': '停止录制并上传',
    'log.recordStarted': '开始录制本次会话画面',
    'log.recordStopped': '录制结束：{seconds}s / {kb} KB，正在上传...',
    'log.recordUploaded': '录像已上传并通过索引登记（id={id}，{kb} KB）',
    'log.recordUploadFailed': '录像上传失败：{error}',
    'log.recordThumbFailed': '预览图上传失败：{error}（录像本身已保存）',
    'log.recordRetry': '上传中断，正在重试（{label}，第 {attempt} 次）',
    'log.recordNoStream': '录制失败：当前还没有可录制的视频流',
    'log.recordUnsupported': '录制失败：当前浏览器不支持 MediaRecorder',
    'log.recordNoSession': '录制失败：会话已失效，请重新登录后再试',
    'log.recordEmpty': '录制结束：没有收到任何画面数据',

    // Mobile toolbar
    'mobile.keyboard': '键盘',
    'mobile.hideKeyboard': '收起键盘',
    'mobile.more': '更多',
    'mobile.settings': '会话设置',
    'mobile.click': '左键',
    'mobile.drag': '拖拽',
    'mobile.help': '手势',
    'mobile.backspace': '退格',
    'mobile.left': '向左',
    'mobile.right': '向右',
    'mobile.up': '向上',
    'mobile.down': '向下',
    'mobile.gestures': '触控板：单指滑动移动光标；轻点为左键，连点两次为双击，轻点后再次按住滑动可拖拽，抬手释放。长按为右键。双指滑动始终滚动；双指捏合缩放，画面自动跟随光标。也可点“拖拽”后单指滑动，抬手释放；点“适应屏幕”恢复全貌。',
    'mobile.rightClick': '右键',
    'mobile.logs': '日志',
    'mobile.zoom': '适应屏幕',
    'mobile.fullscreen': '全屏',
    'mobile.close': '关闭',

    // ========== Floating toolbar ==========
    'menu.smartBoost': '智能加速',
    'menu.targetFramerate': '目标帧率',
    'menu.resolution': '分辨率',
    'menu.bitrate': '最低码率',
    'menu.automatic': '自动',
    'menu.fitWindow': '适应窗口',
    'menu.videoStats': '视频统计',
    'menu.muteAudio': '静音',
    'menu.unmuteAudio': '取消静音',
    'menu.screenshot': '截图',
    'menu.logs': '日志',
    'menu.sendCAD': '发送 Ctrl+Alt+Del',
    'menu.lockScreen': '锁定屏幕',
    'menu.privacyScreen': '隐私屏幕',
    'menu.disablePrivacyScreen': '关闭隐私屏幕',
    'menu.uploadFile': '上传文件',
    'menu.downloadFile': '从主机下载',
    'menu.transfers': '传输列表',
    'menu.transfersCount': '传输列表 ({count})',
    'menu.fileManager': '远程文件',
    'menu.virtualDisplay': '虚拟显示器',
    'menu.addDisplay': '添加 {resolution} @{hz}Hz',
    'menu.removeDisplay': '移除 #{index} ({resolution})',
    'menu.removeAllDisplays': '移除全部',
    'menu.displays': '显示器',
    'menu.disconnect': '断开连接',
    'menu.original': '原始',
    'menu.off': '关闭',
    'menu.office': '办公',
    'menu.gaming': '游戏',

    // ========== Web file manager ==========
    'files.title': '远程文件',
    'files.close': '关闭',
    'files.up': '上一级',
    'files.drives': '磁盘',
    'files.uploadHere': '上传到此处',
    'files.saveZip': '下载 ZIP',
    'files.listTruncated': '仅显示部分文件。请进入子目录查看更多。',
    'files.navigationLocked': '正在传输，完成或取消后可切换目录。',
    'files.browserUnavailable': '无法读取目录。请刷新，或使用下方的单文件传输。',
    'files.pathPlaceholder': '被控端路径',
    'files.go': '前往',
    'files.newFolder': '新建文件夹',
    'files.upload': '上传',
    'files.refresh': '刷新',
    'files.itemCount': '{count} 项',
    'files.loading': '正在读取...',
    'files.uploading': '正在上传 {name}：{percent}%',
    'files.name': '名称',
    'files.size': '大小',
    'files.actions': '操作',
    'files.preview': '文本预览',
    'files.cancel': '取消',
    'files.confirm': '确定',
    'files.newFolderPrompt': '新建文件夹名称',
    'files.created': '已创建 {name}',
    'files.renamePrompt': '新名称',
    'files.renamed': '已重命名为 {name}',
    'files.deleteConfirm': '将“{name}”移到 .quickdesk-trash？',
    'files.trashed': '已将 {name} 移到回收目录',
    'files.previewTruncated': '仅显示文件开头部分。请下载后查看完整内容。',
    'files.downloaded': '已下载 {name}',
    'files.downloadSelected': '下载所选（{count}）',
    'files.chooseDestination': '选择保存文件夹',
    'files.selectForDownload': '选择下载 {name}',
    'files.downloading': '正在下载 {name}',
    'files.downloadSeparately': '当前浏览器无法选择文件夹，请逐个下载。',
    'files.downloadRequested': '已交给浏览器下载：{name}',
    'files.batchDownloadResult': '{folder}：成功 {success}，失败 {failed}，同名跳过 {skipped}',
    'files.uploadedCount': '已上传 {count} 个文件',
    'files.empty': '此目录为空',
    'files.rename': '重命名',
    'files.download': '下载',
    'files.trash': '移到回收目录',

    // ========== remote-main.js log/status ==========
    'log.missingParams': '缺少连接参数 (device, code)',
    'status.missingParams': '缺少连接参数',
    'log.fetchingIce': '正在获取 ICE 配置...',
    'log.iceServers': 'ICE 配置: {count} 个服务器',
    'log.connectingTo': '连接到 {deviceId}...',
    'log.preferredCodec': '首选视频编码器: {codec}',
    'log.controlReady': 'Control DataChannel 就绪',
    'log.eventReady': 'Event DataChannel 就绪',
    'log.hostCaps': 'Host 能力: {caps}',
    'log.negotiatedCaps': 'Negotiated caps: SAS={sas} Lock={lock} FileTransfer={ft}',
    'log.fileManagerReady': 'Host file manager capabilities are ready',
    'log.fileManagerUnavailable': 'The host does not expose the full file manager toolset',
    'log.skillBridgeInvalidJson': 'The host skill bridge returned invalid JSON',
    'log.fileManagerReady': '主机文件管理能力已就绪',
    'log.fileManagerUnavailable': '主机未提供完整文件管理能力',
    'log.skillBridgeInvalidJson': '主机技能桥返回了无效 JSON',
    'log.uploadComplete': 'Upload complete: {filename}',
    'log.uploadFailed': 'Upload failed: {error}',
    'log.downloadStarted': 'Download started: {filename}',
    'log.downloadComplete': 'Download complete: {filename}',
    'log.downloadFailed': 'Download failed: {error}',
    'log.connectFailed': '连接失败: {error}',
    'status.connectFailed': '连接失败',
    'log.stateChange': '状态: {from} -> {to}',
    'status.connected': '已连接',
    'status.failed': '连接失败',
    'status.closed': '连接已关闭',
    'status.disconnected': '已断开',
    // §2.15 signaling error codes surfaced to the status pill
    'status.reason.HOST_OFFLINE': '对方设备当前不在线',
    'status.reason.PRESENCE_UNAVAILABLE': '暂时无法查询设备在线状态，请稍后重试。',
    'status.reason.NETWORK_ERROR': '网络错误，请检查连接。',
    'status.reason.SERVICE_UNAVAILABLE': '服务暂不可用，请稍后重试。',
    'status.reason.PEER_DISCONNECTED': '对方设备中途掉线',
    'status.reason.TOKEN_INVALID': '信令 token 无效，请重试',
    'status.reason.AUTH_INVALID': '信令鉴权失败，请重试',
    'status.reason.TURN_UNAVAILABLE': 'TURN 中继不可用。请检查中继配置和网络，或在设置中切换为自动选择。',
    'log.trackReceived': '收到 {kind} 轨道, stream={stream}',
    'log.audioTrack': '音频轨道: enabled={enabled}, muted={muted}, readyState={state}',
    'log.ignoreStream': '忽略未选择的视频流 {stream}',
    'status.monitorMissing': '原显示器不可用，请在工具栏手动选择其他显示器。',
    'status.monitorWaiting': '等待所选显示器的画面…',
    'role.watch': '切为仅观看',
    'phase.title': '诊断',
    'phase.retry': '重新连接',
    'phase.ICE_CONFIG': '获取网络配置',
    'phase.CONNECTING': '连接信令服务',
    'phase.INITIATING': '发起会话',
    'phase.ACCEPTING': '等待主机响应',
    'phase.AUTHENTICATING': '验证会话',
    'phase.CONNECTED': '传输已连接',
    'phase.AUTHORIZED': '权限确认',
    'phase.FIRST_FRAME': '已显示首帧',
    'phase.NO_FRAME': '未收到画面',
    'phase.FAILED': '连接失败',
    'phase.CLOSED': '连接已关闭',
    'role.file': '仅传文件',
    'role.fileHint': '此会话不接收远端桌面，也不发送键鼠输入。',
    'role.noFiles': '主机没有开放文件传输，请检查被控端版本及权限。',
    'role.take': '仅观看 · 申请控制',
    'role.denied': '主机未授权',
    'role.wait': '等待授权…',
    'role.confirmed': '主机已确认会话权限',
    'role.local': '旧主机，仅本地限制输入',
    'log.audioMerged': '音频轨道已合并到视频流',
    'log.autoplayFailed': '视频自动播放失败: {error}',
    'log.videoResolution': '视频分辨率: {width}x{height}',
    'log.videoLayout': '=== 收到 VideoLayout: {count} 个显示器 ===',
    'log.selectMonitor': '选择显示器: {width}x{height}',
    'log.sentConfig': '已发送初始配置',
    'log.sentCAD': 'Sent Ctrl+Alt+Del',
    'log.sentLock': 'Sent Lock Screen',
    'log.privacyScreenEnabled': '已开启隐私屏幕',
    'log.privacyScreenDisabled': '已关闭隐私屏幕',
    'log.uploadingFile': 'Uploading file: {name} ({size} bytes)',
    'log.downloadCancelled': 'Download cancelled by user',
    'log.savePickerError': 'Save picker error: {error}',
    'log.downloadStreaming': 'Requested file download (streaming to disk)',
    'log.downloadBuffered': 'Requested file download (buffered)',
    'log.targetFps': '目标帧率: {fps} FPS',
    'log.boostMode': '帧率增强: {mode}',
    'log.minBitrate': '最低码率设为 {bitrate}',
    'log.resolution': '分辨率: {width}x{height}',
    'log.audioToggle': '音频: {state}',
    'log.audioOn': '开启',
    'log.audioOff': '关闭',
    'log.noVideoScreenshot': '无视频可截图',
    'log.screenshotSaved': '截图已保存',
    'log.vdCreated': '虚拟显示器已创建: #{index} {resolution}',
    'log.vdRemoved': '虚拟显示器已移除: #{index}',
    'log.vdRemovedAll': '所有虚拟显示器已移除',
    'log.vdError': '虚拟显示器错误: {message}',
    'log.vdQuery': '虚拟显示器查询: {count} 个活跃',
    'log.switchDisplay': '切换到显示器 #{index}',
    'drop.text': 'Drop files here to upload',
    'overlay.clickToUnmute': 'Click to enable audio',
    'overlay.clickToPlay': 'Click to start video',

    // ========== connection-ui.js ==========
    'connui.inputRequired': '请输入设备 ID 和访问码',
    'connui.connecting': '连接中...',
    'connui.connected': '已连接',
    'connui.disconnected': '未连接',
    'connui.failed': '连接失败',

    // ========== video-stats.js ==========
    'stats.title': 'Video Stats',
    'stats.sectionConnection': 'CONNECTION',
    'stats.sectionIce': 'ICE / ROUTE',
    'stats.clientCandidates': 'CLIENT CANDIDATES',
    'stats.hostCandidates': 'HOST CANDIDATES',
    'stats.rtt': 'RTT',
    'stats.fps': 'Frame Rate',
    'stats.bitrate': 'Bandwidth',
    'stats.resolution': 'Resolution',
    'stats.codec': 'Codec',
    'stats.decoder': 'Decoder',
    'stats.jitter': 'Jitter',
    'stats.packetRate': 'Packet Rate',
    'stats.packetsLost': 'Packets Lost',
    'stats.framesDropped': 'Frames Dropped',
    'stats.routeType': 'Type',
    'stats.protocol': 'Protocol',
    'stats.localAddr': 'Local',
    'stats.remoteAddr': 'Remote',

    // Language selector
    'lang.label': '语言',

    // ========== User system ==========
    'nav.devices': '设备列表',
    'user.login': '登录',
    'user.logout': '退出登录',
    'user.register': '注册',
    'user.username': '用户名',
    'user.password': '密码',
    'user.phone': '手机号',
    'user.email': '邮箱',
    'user.noAccount': '没有账号？去注册',
    'user.hasAccount': '已有账号？去登录',
    'user.cancel': '取消',
    'user.smsLogin': '短信验证码登录',
    'user.passwordLogin': '账号密码登录',
    'user.smsCode': '验证码',
    'user.sendCode': '发送验证码',
    'user.codeSent': '验证码已发送',
    'user.phoneRequired': '请输入手机号',
    'user.phoneCodeRequired': '请输入手机号和验证码',
    'user.optional': '可选',
    'user.clickToLogin': '点击登录',
    'user.inputRequired': '请填写用户名和密码',
    'user.loginSuccess': '登录成功',
    'user.registerSuccess': '注册成功，请登录',
    'user.logoutSuccess': '已退出登录',

    // Device list
    'devices.title': '设备列表',
    'devices.myDevices': '我的设备',
    'devices.myFavorites': '我的收藏',
    'devices.noDevices': '暂无绑定设备',
    'devices.noFavorites': '暂无收藏设备',
    'devices.loginRequired': '请先登录以查看设备列表',
    'devices.connect': '连接',
    'devices.setRemark': '设置备注',
    'devices.device': '设备',
    'devices.noAccessCode': '无访问码',
    'devices.removeFavorite': '移除收藏',
    'devices.addFavorite': '添加收藏',
    'devices.online': '在线',
    'devices.offline': '离线',
    'devices.unbind': '解绑',
    'devices.editFavorite': '编辑',
    'devices.connectionLogs': '连接记录',
    'devices.noLogs': '暂无连接记录',
};

const en = {
    'files.transfer.finalizing': 'Saving',
    'files.downloadReceived': 'Received {filename}; browser download requested. Check the browser for its save result.',
    'files.downloadAckFailed': 'File received/saved locally, but the host acknowledgement could not be sent',
    'files.folderUnsupported': 'Folders are not supported; select regular files',
    'files.transferUnavailable': 'File transfer unavailable, queue full or invalid file',
    'files.transfer.queued': 'Queued',
    // ========== index.html ==========
    'app.title': 'QuickDesk Web Client',
    'nav.remote': 'Remote',
    'nav.settings': 'Settings',
    'nav.about': 'About',
    'version.label': 'Web Client v1.0.0',

    // Remote page
    'remote.title': 'Remote Control',
    'connect.title': 'Connect to Remote Device',
    'connect.server': 'Signaling Server',
    'connect.deviceId': 'Device ID',
    'connect.deviceId.placeholder': 'Enter remote device ID',
    'connect.accessCode': 'Access Code',
    'connect.accessCode.placeholder': 'Enter access code',
    'connect.button': 'Connect',
    'connect.inputRequired': 'Please enter Device ID and Access Code',
    'connect.connecting': 'Connecting to {deviceId}...',

    // History
    'history.title': 'Connection History',
    'history.empty': 'No connection history',
    'history.deleted': 'History record deleted',
    'history.connectCount': '{count} connections',
    'history.fill': 'Fill',
    'history.delete': 'Delete',

    // Time
    'time.justNow': 'just now',
    'time.minutesAgo': '{n} min ago',
    'time.hoursAgo': '{n} hr ago',
    'time.daysAgo': '{n} days ago',

    // Settings
    'settings.title': 'Settings',
    'settings.network': 'Network Settings',
    'settings.signalingServer': 'Signaling Server',
    'settings.signalingServerDesc': 'Set the default signaling server address for WebRTC connection negotiation.',
    'settings.signalingServer.placeholder': 'wss://qdsignaling.quickcoder.cc',
    'settings.signalingServerSaved': 'Signaling server address saved',
    'settings.video': 'Video Settings',
    'settings.videoCodec': 'Preferred Video Codec',
    'settings.videoCodecDesc': 'Choose the video codec for remote connections. Actual codec depends on host support.',
    'settings.codecChanged': 'Video codec set to {codec}, effective on next connection',

    // About
    'about.title': 'About',
    'about.desc': 'The first AI-native remote desktop. Built-in MCP Server lets any AI Agent view and control remote computers. Powered by Chromium Remoting technology, refined by Google for over a decade, delivering industrial-grade performance, security, and stability.',
    'about.links': 'Links',
    'about.sourceCode': 'Source Code',
    'about.basedOn': 'Based on Chromium Remoting',
    'about.license': 'License',
    'about.licenseDesc': 'QuickDesk is open-sourced under the MIT License. The quickdesk-remoting component is based on Chromium and licensed under the BSD 3-Clause License.',

    // ========== remote.html ==========
    'remote.connecting': 'Connecting...',
    'remote.waitingVideo': 'Waiting for video...',
    'remote.clickToUnmute': 'Click to enable audio',
    'remote.clickToPlay': 'Click to start video',
    'remote.logs': 'Logs',
    'remote.clear': 'Clear',
    'remote.startRecording': 'Record this session',
    'remote.stopRecording': 'Stop recording and upload',
    'log.recordStarted': 'Recording this session',
    'log.recordStopped': 'Recording finished: {seconds}s / {kb} KB, uploading...',
    'log.recordUploaded': 'Recording uploaded and indexed (id={id}, {kb} KB)',
    'log.recordUploadFailed': 'Recording upload failed: {error}',
    'log.recordThumbFailed': 'Preview upload failed: {error} (the recording itself was saved)',
    'log.recordRetry': 'Upload interrupted, retrying ({label}, attempt {attempt})',
    'log.recordNoStream': 'Recording failed: no video stream is attached yet',
    'log.recordUnsupported': 'Recording failed: this browser has no MediaRecorder support',
    'log.recordNoSession': 'Recording failed: session expired, sign in again',
    'log.recordEmpty': 'Recording finished: no frame data was captured',

    // Mobile toolbar
    'mobile.keyboard': 'Keyboard',
    'mobile.hideKeyboard': 'Hide keyboard',
    'mobile.more': 'More',
    'mobile.settings': 'Session settings',
    'mobile.click': 'Click',
    'mobile.drag': 'Drag',
    'mobile.help': 'Help',
    'mobile.backspace': 'Backspace',
    'mobile.left': 'Left arrow',
    'mobile.right': 'Right arrow',
    'mobile.up': 'Up arrow',
    'mobile.down': 'Down arrow',
    'mobile.gestures': 'Touchpad: slide one finger to move the cursor; tap to click; tap twice to double-click; tap then drag to hold the left button, lift to release. Hold for right-click. Slide two fingers to scroll at any zoom. Pinch to zoom; the view follows the cursor. Or tap Drag, swipe one finger, and lift to release. Fit resets the view.',
    'mobile.rightClick': 'Right Click',
    'mobile.logs': 'Logs',
    'mobile.zoom': 'Fit',
    'mobile.fullscreen': 'Fullscreen',
    'mobile.close': 'Close',

    // ========== Floating toolbar ==========
    'menu.smartBoost': 'Smart Boost',
    'menu.targetFramerate': 'Target Framerate',
    'menu.resolution': 'Resolution',
    'menu.bitrate': 'Minimum bitrate',
    'menu.automatic': 'Automatic',
    'menu.fitWindow': 'Fit Window',
    'menu.videoStats': 'Video Stats',
    'menu.muteAudio': 'Mute Audio',
    'menu.unmuteAudio': 'Unmute Audio',
    'menu.screenshot': 'Screenshot',
    'menu.logs': 'Logs',
    'menu.sendCAD': 'Send Ctrl+Alt+Del',
    'menu.lockScreen': 'Lock Screen',
    'menu.privacyScreen': 'Privacy Screen',
    'menu.disablePrivacyScreen': 'Disable Privacy Screen',
    'menu.uploadFile': 'Upload File',
    'menu.downloadFile': 'Download from Host',
    'menu.transfers': 'Transfers',
    'menu.transfersCount': 'Transfers ({count})',
    'menu.fileManager': 'Remote Files',
    'menu.virtualDisplay': 'Virtual Display',
    'menu.addDisplay': 'Add {resolution} @{hz}Hz',
    'menu.removeDisplay': 'Remove #{index} ({resolution})',
    'menu.removeAllDisplays': 'Remove All',
    'menu.displays': 'Displays',
    'menu.disconnect': 'Disconnect',
    'menu.original': 'Original',
    'menu.off': 'Off',
    'menu.office': 'Office',
    'menu.gaming': 'Gaming',

    // ========== Web file manager ==========
    'files.title': 'Remote Files',
    'files.close': 'Close',
    'files.up': 'Up',
    'files.drives': 'Drives',
    'files.uploadHere': 'Upload here',
    'files.saveZip': 'Download ZIP',
    'files.listTruncated': 'Only part of this directory is shown.',
    'files.navigationLocked': 'Finish or cancel transfers before changing directories.',
    'files.browserUnavailable': 'Cannot list files. Refresh or use the individual transfers below.',
    'files.pathPlaceholder': 'Path on the controlled machine',
    'files.go': 'Go',
    'files.newFolder': 'New Folder',
    'files.upload': 'Upload',
    'files.refresh': 'Refresh',
    'files.itemCount': '{count} items',
    'files.loading': 'Loading...',
    'files.uploading': 'Uploading {name}: {percent}%',
    'files.name': 'Name',
    'files.size': 'Size',
    'files.actions': 'Actions',
    'files.preview': 'Text Preview',
    'files.cancel': 'Cancel',
    'files.confirm': 'Confirm',
    'files.newFolderPrompt': 'New folder name',
    'files.created': 'Created {name}',
    'files.renamePrompt': 'New name',
    'files.renamed': 'Renamed to {name}',
    'files.deleteConfirm': 'Move "{name}" to .quickdesk-trash?',
    'files.trashed': 'Moved {name} to the trash directory',
    'files.previewTruncated': 'Only the beginning of the file is shown. Download it for the full content.',
    'files.downloaded': 'Downloaded {name}',
    'files.downloadSelected': 'Download selected ({count})',
    'files.chooseDestination': 'Choose a destination folder',
    'files.selectForDownload': 'Select {name} for download',
    'files.downloading': 'Downloading {name}',
    'files.downloadSeparately': 'This browser cannot choose a folder. Download files individually.',
    'files.downloadRequested': 'Browser download requested: {name}',
    'files.batchDownloadResult': '{folder}: {success} saved, {failed} failed, {skipped} skipped (name exists)',
    'files.uploadedCount': 'Uploaded {count} files',
    'files.empty': 'This directory is empty',
    'files.rename': 'Rename',
    'files.download': 'Download',
    'files.trash': 'Move to trash directory',

    // ========== remote-main.js log/status ==========
    'log.missingParams': 'Missing connection parameters (device, code)',
    'status.missingParams': 'Missing parameters',
    'log.fetchingIce': 'Fetching ICE configuration...',
    'log.iceServers': 'ICE config: {count} server(s)',
    'log.connectingTo': 'Connecting to {deviceId}...',
    'log.preferredCodec': 'Preferred video codec: {codec}',
    'log.controlReady': 'Control DataChannel ready',
    'log.eventReady': 'Event DataChannel ready',
    'log.hostCaps': 'Host capabilities: {caps}',
    'log.negotiatedCaps': 'Negotiated caps: SAS={sas} Lock={lock} FileTransfer={ft}',
    'log.uploadComplete': 'Upload complete: {filename}',
    'log.uploadFailed': 'Upload failed: {error}',
    'log.downloadStarted': 'Download started: {filename}',
    'log.downloadComplete': 'Download complete: {filename}',
    'log.downloadFailed': 'Download failed: {error}',
    'log.connectFailed': 'Connection failed: {error}',
    'status.connectFailed': 'Connection failed',
    'log.stateChange': 'State: {from} -> {to}',
    'status.connected': 'Connected',
    'status.failed': 'Connection failed',
    'status.closed': 'Connection closed',
    'status.disconnected': 'Disconnected',
    'status.reason.HOST_OFFLINE': 'The target device is offline',
    'status.reason.PRESENCE_UNAVAILABLE': 'Cannot check device status right now. Try again later.',
    'status.reason.NETWORK_ERROR': 'Network error. Check your connection.',
    'status.reason.SERVICE_UNAVAILABLE': 'Service temporarily unavailable. Try again later.',
    'status.reason.PEER_DISCONNECTED': 'The peer disconnected during the session',
    'status.reason.TOKEN_INVALID': 'Signal token invalid, please retry',
    'status.reason.AUTH_INVALID': 'Signaling auth failed, please retry',
    'status.reason.TURN_UNAVAILABLE': 'TURN relay unavailable. Check the relay configuration and network, or choose Automatic in Settings.',
    'log.trackReceived': 'Received {kind} track, stream={stream}',
    'log.audioTrack': 'Audio track: enabled={enabled}, muted={muted}, readyState={state}',
    'log.ignoreStream': 'Ignoring unselected video stream {stream}',
    'status.monitorMissing': 'The original display is unavailable. Choose a display in the toolbar.',
    'status.monitorWaiting': 'Waiting for the selected display…',
    'role.watch': 'Switch to view only',
    'phase.title': 'Diagnostics',
    'phase.retry': 'Reconnect',
    'phase.ICE_CONFIG': 'Loading network settings',
    'phase.CONNECTING': 'Connecting to signaling',
    'phase.INITIATING': 'Starting session',
    'phase.ACCEPTING': 'Waiting for host',
    'phase.AUTHENTICATING': 'Authenticating',
    'phase.CONNECTED': 'Transport connected',
    'phase.AUTHORIZED': 'Access confirmed',
    'phase.FIRST_FRAME': 'First frame received',
    'phase.NO_FRAME': 'No video received',
    'phase.FAILED': 'Connection failed',
    'phase.CLOSED': 'Session closed',
    'role.file': 'Files only',
    'role.fileHint': 'No remote desktop or keyboard and mouse input is active.',
    'role.noFiles': 'File transfer is unavailable. Check host support and permissions.',
    'role.take': 'View only · Request control',
    'role.denied': 'Access denied',
    'role.wait': 'Awaiting permission…',
    'role.confirmed': 'Role confirmed by host',
    'role.local': 'Legacy host, local input restrictions only',
    'log.audioMerged': 'Audio track merged to video stream',
    'log.autoplayFailed': 'Video autoplay failed: {error}',
    'log.videoResolution': 'Video resolution: {width}x{height}',
    'log.videoLayout': '=== Received VideoLayout: {count} monitor(s) ===',
    'log.selectMonitor': 'Selected monitor: {width}x{height}',
    'log.sentConfig': 'Initial config sent',
    'log.sentCAD': 'Sent Ctrl+Alt+Del',
    'log.sentLock': 'Sent Lock Screen',
    'log.privacyScreenEnabled': 'Privacy screen enabled',
    'log.privacyScreenDisabled': 'Privacy screen disabled',
    'log.uploadingFile': 'Uploading file: {name} ({size} bytes)',
    'log.downloadCancelled': 'Download cancelled by user',
    'log.savePickerError': 'Save picker error: {error}',
    'log.downloadStreaming': 'Requested file download (streaming to disk)',
    'log.downloadBuffered': 'Requested file download (buffered)',
    'log.targetFps': 'Target framerate: {fps} FPS',
    'log.boostMode': 'Framerate boost: {mode}',
    'log.minBitrate': 'Minimum bitrate set to {bitrate}',
    'log.resolution': 'Resolution: {width}x{height}',
    'log.audioToggle': 'Audio: {state}',
    'log.audioOn': 'on',
    'log.audioOff': 'off',
    'log.noVideoScreenshot': 'No video to capture',
    'log.screenshotSaved': 'Screenshot saved',
    'log.vdCreated': 'Virtual display created: #{index} {resolution}',
    'log.vdRemoved': 'Virtual display removed: #{index}',
    'log.vdRemovedAll': 'All virtual displays removed',
    'log.vdError': 'Virtual display error: {message}',
    'log.vdQuery': 'Virtual display query: {count} active',
    'log.switchDisplay': 'Switched to display #{index}',
    'drop.text': 'Drop files here to upload',
    'overlay.clickToUnmute': 'Click to enable audio',
    'overlay.clickToPlay': 'Click to start video',

    // ========== connection-ui.js ==========
    'connui.inputRequired': 'Please enter Device ID and Access Code',
    'connui.connecting': 'Connecting...',
    'connui.connected': 'Connected',
    'connui.disconnected': 'Not connected',
    'connui.failed': 'Connection failed',

    // ========== video-stats.js ==========
    'stats.title': 'Video Stats',
    'stats.sectionConnection': 'CONNECTION',
    'stats.sectionIce': 'ICE / ROUTE',
    'stats.clientCandidates': 'CLIENT CANDIDATES',
    'stats.hostCandidates': 'HOST CANDIDATES',
    'stats.rtt': 'RTT',
    'stats.fps': 'Frame Rate',
    'stats.bitrate': 'Bandwidth',
    'stats.resolution': 'Resolution',
    'stats.codec': 'Codec',
    'stats.decoder': 'Decoder',
    'stats.jitter': 'Jitter',
    'stats.packetRate': 'Packet Rate',
    'stats.packetsLost': 'Packets Lost',
    'stats.framesDropped': 'Frames Dropped',
    'stats.routeType': 'Type',
    'stats.protocol': 'Protocol',
    'stats.localAddr': 'Local',
    'stats.remoteAddr': 'Remote',

    // Language selector
    'lang.label': 'Language',

    // ========== User system ==========
    'nav.devices': 'Devices',
    'user.login': 'Login',
    'user.logout': 'Logout',
    'user.register': 'Register',
    'user.username': 'Username',
    'user.password': 'Password',
    'user.phone': 'Phone',
    'user.email': 'Email',
    'user.noAccount': "Don't have an account? Register",
    'user.hasAccount': 'Already have an account? Login',
    'user.cancel': 'Cancel',
    'user.smsLogin': 'Login with SMS',
    'user.passwordLogin': 'Login with password',
    'user.smsCode': 'Verification code',
    'user.sendCode': 'Send code',
    'user.codeSent': 'Verification code sent',
    'user.phoneRequired': 'Please enter phone number',
    'user.phoneCodeRequired': 'Please enter phone number and verification code',
    'user.optional': 'optional',
    'user.clickToLogin': 'Click to login',
    'user.inputRequired': 'Please enter username and password',
    'user.loginSuccess': 'Login successful',
    'user.registerSuccess': 'Registration successful, please login',
    'user.logoutSuccess': 'Logged out',

    // Device list
    'devices.title': 'Devices',
    'devices.myDevices': 'My Devices',
    'devices.myFavorites': 'My Favorites',
    'devices.noDevices': 'No bound devices',
    'devices.noFavorites': 'No favorite devices',
    'devices.loginRequired': 'Please login to view device list',
    'devices.connect': 'Connect',
    'devices.setRemark': 'Set Remark',
    'devices.device': 'Device',
    'devices.noAccessCode': 'No access code',
    'devices.removeFavorite': 'Remove Favorite',
    'devices.addFavorite': 'Add Favorite',
    'devices.online': 'Online',
    'devices.offline': 'Offline',
    'devices.unbind': 'Unbind',
    'devices.editFavorite': 'Edit',
    'devices.connectionLogs': 'Connection Logs',
    'devices.noLogs': 'No connection logs',
};

const dictionaries = { 'zh-CN': zh, 'en-US': en };

let currentLocale = null;

function detectLocale() {
    const saved = localStorage.getItem(STORAGE_KEY);
    if (saved && dictionaries[saved]) return saved;
    return navigator.language.startsWith('zh') ? 'zh-CN' : 'en-US';
}

function ensureLocale() {
    if (!currentLocale) {
        currentLocale = detectLocale();
    }
}

/**
 * Translate a key with optional parameter substitution.
 * Parameters are specified as {name} in the dictionary string.
 *
 * @param {string} key
 * @param {Object} [params]
 * @returns {string}
 */
export function t(key, params) {
    ensureLocale();
    const dict = dictionaries[currentLocale] || en;
    let text = dict[key] ?? en[key] ?? key;
    if (params) {
        for (const [k, v] of Object.entries(params)) {
            text = text.replaceAll(`{${k}}`, v);
        }
    }
    return text;
}

/**
 * Set the active locale and persist to localStorage.
 * @param {string} locale - 'zh-CN' or 'en-US'
 */
export function setLocale(locale) {
    if (!dictionaries[locale]) return;
    currentLocale = locale;
    localStorage.setItem(STORAGE_KEY, locale);
}

/**
 * Get the currently active locale.
 * @returns {string}
 */
export function getLocale() {
    ensureLocale();
    return currentLocale;
}

/**
 * @returns {string[]}
 */
export function getSupportedLocales() {
    return ['zh-CN', 'en-US'];
}

/**
 * Walk all elements with [data-i18n] and replace textContent.
 * Elements with [data-i18n-placeholder] get their placeholder replaced.
 * Elements with [data-i18n-title] get their title replaced.
 */
export function applyI18n() {
    ensureLocale();
    document.querySelectorAll('[data-i18n]').forEach(el => {
        const key = el.getAttribute('data-i18n');
        if (key) el.textContent = t(key);
    });
    document.querySelectorAll('[data-i18n-placeholder]').forEach(el => {
        const key = el.getAttribute('data-i18n-placeholder');
        if (key) el.placeholder = t(key);
    });
    document.querySelectorAll('[data-i18n-aria-label]').forEach(el => {
        el.setAttribute('aria-label', t(el.getAttribute('data-i18n-aria-label')));
    });
    document.querySelectorAll('[data-i18n-title]').forEach(el => {
        const key = el.getAttribute('data-i18n-title');
        if (key) el.title = t(key);
    });
}
