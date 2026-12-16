// Labels shared by the admin workspace, using the same keys in both locales.
const labels = {
 "monitor": ["运行概览", "Overview"],
 "assets": ["设备与用户", "Devices & users"],
 "operations": ["运维与审计", "Operations"],
 "admin": ["系统管理", "Administration"],
 "openMenu": ["展开导航", "Open navigation"],
 "closeMenu": ["收起导航", "Close navigation"],
 "super": ["超级管理员", "Super administrator"],
 "operator": ["管理员", "Administrator"],
 "language": ["切换语言", "Language"],
 "preferences": ["账户与安全", "Account & security"],
 "confirmLogout": ["退出当前管理账户？", "Sign out of this admin account?"],
 "retry": ["重试", "Retry"],
 "changed": ["有未保存的更改", "Unsaved changes"],
 "discard": ["放弃更改", "Discard changes"],
 "leave": ["更改尚未保存，离开后将丢失。", "Leaving will discard your unsaved changes."],
 "stay": ["继续编辑", "Keep editing"],
 "readError": ["加载失败，请重试", "Unable to load. Try again."],
 "prev": ["上一页", "Previous"],
 "next": ["下一页", "Next"],
 "refreshAt": ["更新于 {time}", "Updated {time}"],
 "noMatch": ["没有匹配的记录", "No matching records"],
 "filterReset": ["清除筛选", "Clear filters"],
 "exportPage": ["导出本页", "Export page"],
 "cancelSelection": ["取消选择", "Clear selection"],
 "justNow": ["刚刚", "Just now"],
 "newTab": ["在新标签页打开", "Open in a new tab"],
 "secondStep": ["验证身份", "Verify your identity"],
 "enterAuthenticator": ["输入 {name} 的身份验证器生成的 6 位动态码。", "Enter the six-digit code from the authenticator for {name}."],
 "verify": ["验证并登录", "Verify and sign in"],
 "changeAccount": ["返回账号登录", "Back to sign in"],
 "clearAdmin": ["清除本机后台登录信息", "Clear saved admin sign-in"],
 "clearedAdmin": ["已清除本机后台登录信息", "Local admin sign-in cleared"]
}

const messages = index => Object.fromEntries(Object.entries(labels).map(([key, pair]) => [key, pair[index]]))
export const zh = messages(0)
export const en = messages(1)
