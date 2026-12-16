export const zh = {
  caption: '将选定事件发送到已配置的接收端。测试只发送一条模拟事件。',
  destination: '接收端', last: '最近投递', never: '尚未投递', unavailable: '未收到响应',
  signed: '已签名', unsigned: '未签名', secret: '签名密钥', secretHint: '可选，用于 HMAC-SHA256 签名',
  keepSecret: '留空保留现有密钥', clearSecret: '移除签名密钥', keepURL: '留空保留原地址，修改时填写完整 URL',
  masked: '地址仅显示来源和指纹，路径与查询参数已隐藏。', urlHint: '建议使用 HTTPS。内网地址需由管理员配置允许访问的网段。',
  online: '已绑定设备上线或离线', rotated: '设备密钥轮换', turn: 'TURN 配置变更', revoked: '会话撤销（匿名）',
  legacy: '未支持', legacyHint: '以下旧事件不会投递。可以保留，也可以移除后另选有效事件。',
  invalid: '请填写名称、有效的接收地址并选择至少一个支持的事件。',
  test: '向「{name}」的接收端 {target} 发送一条签名配置与正式投递相同的测试事件？即使此项已停用，也会发送一次。',
  submitTest: '发送测试', delivered: '接收端已确认，HTTP {status}', failed: '接收端未确认，HTTP {status}',
  failedSave: '保存失败，原配置未更改。请刷新后重试。', failedLoad: '无法读取 Webhook 列表，请重试。',
  failedDelete: '未能删除该接收端，请刷新后重试。', failedTest: '未确认测试结果，请刷新并检查接收端。',
  timeout: '接收端响应超时。', network: '无法连接接收端，请检查地址、网络和证书。',
  blocked: '地址被拦截，请检查 URL 和服务端允许的内网网段。', changed: '接收地址已更改，请刷新后重新确认。',
  notRecorded: '本次结果未能保存，请刷新检查配置。', noEvents: '未选择有效事件', oldServer: '服务端未提供可投递的事件，请先升级服务端。',
  remove: '删除「{name}」的接收端 {target}？该接收端将停止接收事件。'
}

export const en = {
  caption: 'Send selected events to configured receivers. Each test sends one synthetic event.',
  destination: 'Receiver', last: 'Last delivery', never: 'No deliveries yet', unavailable: 'No response',
  signed: 'Signed', unsigned: 'Unsigned', secret: 'Signing secret', secretHint: 'Optional HMAC-SHA256 signing secret',
  keepSecret: 'Leave blank to keep the current secret', clearSecret: 'Remove signing secret', keepURL: 'Leave blank to keep the current URL or enter a complete replacement',
  masked: 'Only the origin and fingerprint are shown. Paths and query parameters are hidden.', urlHint: 'HTTPS is recommended. Private destinations require an allowed subnet on the server.',
  online: 'Bound device online or offline', rotated: 'Device secret rotated', turn: 'TURN configuration changed', revoked: 'Session revoked (anonymous)',
  legacy: 'Unsupported', legacyHint: 'These older events are inactive. Keep them or remove them and select supported events.',
  invalid: 'Enter a name and valid destination and select at least one supported event.',
  test: 'Send one test event to {name} at {target} using its current signing settings? This also sends to disabled receivers.',
  submitTest: 'Send test', delivered: 'Receiver acknowledged with HTTP {status}', failed: 'Receiver rejected the request with HTTP {status}',
  failedSave: 'Could not save. Refresh and try again.', failedLoad: 'Could not load webhooks. Try again.',
  failedDelete: 'Could not delete this receiver. Refresh and try again.', failedTest: 'Delivery was not confirmed. Refresh and check the receiver.',
  timeout: 'The receiver timed out.', network: 'Could not connect. Check the address, network and TLS certificate.',
  blocked: 'Destination blocked. Check the URL and the allowed private networks on the server.', changed: 'The destination changed. Refresh and confirm again.',
  notRecorded: 'This result could not be saved. Refresh to check the configuration.', noEvents: 'No active events', oldServer: 'Upgrade the server to view supported events.',
  remove: 'Delete {name} at {target}? This receiver will stop receiving events.'
}
