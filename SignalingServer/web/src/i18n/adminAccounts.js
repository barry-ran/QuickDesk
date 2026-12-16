const labels = {
  myAccount: ["当前账户","Signed in as"],
  me: ["我","You"],
  list: ["账户列表","Accounts"],
  search: ["搜索用户名或邮箱","Search username or email"],
  readOnly: ["仅超级管理员可以管理账户。你可以设置自己的两步验证。","Only super administrators can manage accounts. You can manage your own two-factor authentication."],
  onlySuper: ["唯一启用的超管","Only active super admin"],
  protected: ["请先启用另一名超级管理员，再停用、降级或删除此账户。","Enable another super administrator before disabling, demoting or deleting this account."],
  factor: ["两步验证","2FA"],
  resetsAccess: ["修改密码、角色或停用账户会让该账户的所有会话退出。","Changing a password or role, or disabling an account, ends all sessions for that account."],
  confirmSelf: ["此操作会结束当前登录和此账户的所有其他会话。是否继续？","This ends your current session and all other sessions for your account. Continue?"],
  signInAgain: ["当前会话已结束，请重新登录。","Session ended. Please sign in again."],
  longPassword: ["密码最多 72 个 UTF-8 字节","Use at most 72 UTF-8 bytes."],
  invalidEmail: ["请填写有效邮箱或留空","Enter a valid email address or leave this field empty."],
  duplicate: ["用户名已被使用","Username already in use."],
  wrongCode: ["验证码不正确，请输入验证器当前的 6 位数字。","Enter the current six-digit code from your authenticator."],
  factorChanged: ["两步验证设置已变化，请检查最新状态。","Two-factor settings changed. Check the latest status."],
  disabled: ["当前账户已停用。","This account is disabled."],
  operationFailed: ["操作失败，请刷新并重试。","Could not complete this action. Refresh and try again."],
}

export const zh = Object.fromEntries(Object.entries(labels).map(([key, values]) => [key, values[0]]))
export const en = Object.fromEntries(Object.entries(labels).map(([key, values]) => [key, values[1]]))
