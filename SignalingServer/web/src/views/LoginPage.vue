<template>
  <main class="login-container">
    <section class="login-card">
      <header>
        <span class="brand-mark"><el-icon><Monitor /></el-icon></span>
        <strong>{{ site.siteName }}</strong>
        <el-button text @click="setLocale(locale === 'zh-CN' ? 'en-US' : 'zh-CN')">{{ locale === 'zh-CN' ? 'English' : '简体中文' }}</el-button>
      </header>
      <h1>{{ challenge ? t('ops.secondStep') : t('login.title') }}</h1>
      <p v-if="challenge">{{ t('ops.enterAuthenticator', { name: form.username }) }}</p>
      <el-form label-position="top" :disabled="busy" @submit.prevent="submit">
        <template v-if="!challenge">
          <el-form-item :label="t('login.username')">
            <el-input v-model.trim="form.username" autocomplete="username" name="username" :prefix-icon="User" autofocus />
          </el-form-item>
          <el-form-item :label="t('login.password')">
            <el-input v-model="form.password" autocomplete="current-password" name="password" type="password" show-password :prefix-icon="Lock" />
          </el-form-item>
        </template>
        <el-form-item v-else :label="t('login.totpRequired')">
          <el-input ref="otpInput" v-model.trim="form.code" inputmode="numeric" maxlength="6" autocomplete="one-time-code"
            :prefix-icon="Key" :placeholder="t('login.totpPlaceholder')" />
        </el-form-item>
        <el-alert v-if="problem" type="error" :closable="false" show-icon :title="problem" />
        <el-button type="primary" native-type="submit" size="large" :loading="busy">
          {{ challenge ? t('ops.verify') : t('login.loginBtn') }}
        </el-button>
      </el-form>
      <el-button v-if="challenge" text :disabled="busy" @click="reset">{{ t('ops.changeAccount') }}</el-button>
      <el-button v-else text :disabled="busy" @click="clearAdmin">{{ t('ops.clearAdmin') }}</el-button>
    </section>
  </main>
</template>

<script setup>
import { reactive, ref, nextTick } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRouter } from 'vue-router'
import { User, Lock, Key, Monitor } from '@element-plus/icons-vue'
import { ElMessage } from 'element-plus'
import { login, loginWithTotp, removeToken } from '../api/auth.js'
import { setLocale } from '../i18n'
import { useSettingsStore } from '../stores/settings.js'

const site = useSettingsStore()
const { t, locale } = useI18n()
const router = useRouter()
const form = reactive({ username: '', password: '', code: '' })
const busy = ref(false)
const challenge = ref(false)
const otpInput = ref()
const problem = ref('')
let ticket = ''

function reset() {
  challenge.value = false
  form.code = form.password = ticket = problem.value = ''
}
function clearAdmin() {
  // Same-origin public WebClient and trusted credentials must remain untouched.
  removeToken()
  reset()
  form.username = ''
  ElMessage.success(t('ops.clearedAdmin'))
}
async function submit() {
  if (busy.value) return
  problem.value = ''
  if (!form.username || !form.password) {
    problem.value = t(!form.username ? 'login.userRequired' : 'login.passRequired')
    return
  }
  if (challenge.value && !/^\d{6}$/.test(form.code)) {
    problem.value = t('login.totpInvalid')
    return
  }
  busy.value = true
  try {
    if (challenge.value && ticket) {
      const once = ticket
      ticket = '' // The server consumes pre_token even when TOTP validation fails.
      await loginWithTotp(once, form.code)
    } else {
      await login(form.username, form.password, form.code || undefined)
    }
    reset()
    await router.replace('/home')
  } catch (e) {
    if (e.code === 'TOTP_REQUIRED') {
      challenge.value = true
      ticket = e.preToken || ''
    } else {
      problem.value = e.status === 401 ? t(challenge.value ? 'login.totpInvalid' : 'login.loginFailed') : e.message
    }
    form.code = ''
  } finally {
    busy.value = false
    await nextTick()
    otpInput.value?.focus()
  }
}
</script>

<style scoped>
.login-container { min-height:100%; height:100dvh; display:grid; place-items:center; padding:16px; box-sizing:border-box; overflow:auto; background:linear-gradient(120deg,#edf3fc,#f7f9fc 55%,#e4efff) }
.login-card { box-sizing:border-box; width:min(100%,406px); padding:clamp(22px,5vw,34px); border:1px solid var(--line); background:#fff; border-radius:16px; box-shadow:0 16px 48px #263e6310 }
header { display:flex; align-items:center; gap:10px; color:var(--ink); font-weight:600; font-size:18px }
header strong { overflow-wrap:anywhere; min-width:0 }
header .el-button { margin-left:auto }
h1 { margin:26px 0 20px; font-size:23px }
p { color:var(--muted); overflow-wrap:anywhere }
form .el-button { margin:6px 0 0; width:100% }
.el-alert { margin-bottom:14px }
.login-card > .el-button { width:100%; margin:14px 0 0; color:var(--muted) }
</style>
