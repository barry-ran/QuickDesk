import { createApp } from 'vue'
import { createPinia } from 'pinia'
import {
  ElAlert, ElButton, ElCard, ElCheckbox, ElCollapse,
  ElColorPicker, ElConfigProvider, ElDatePicker, ElDescriptions,
  ElDialog, ElDropdown, ElEmpty, ElForm, ElIcon,
  ElInput, ElInputNumber, ElLoading, ElMessage, ElMessageBox, ElRadio,
  ElResult, ElSelect, ElSkeleton, ElSwitch, ElTable, ElTag, ElTooltip
} from 'element-plus'
import 'element-plus/dist/index.css'
import App from './App.vue'
import router from './router'
import i18n from './i18n'
import './console.css'

const app = createApp(App)
const pinia = createPinia()

// Views import their own icons. Register only the shared controls used by
// this console so the sign-in screen does not pull every Element Plus module.
for (const plugin of [
  ElAlert, ElButton, ElCard, ElCheckbox, ElCollapse,
  ElColorPicker, ElConfigProvider, ElDatePicker, ElDescriptions,
  ElDialog, ElDropdown, ElEmpty, ElForm, ElIcon,
  ElInput, ElInputNumber, ElLoading, ElMessage, ElMessageBox, ElRadio,
  ElResult, ElSelect, ElSkeleton, ElSwitch, ElTable, ElTag, ElTooltip
]) app.use(plugin)

app.use(pinia)
app.use(router)
app.use(i18n)
app.mount('#app')
