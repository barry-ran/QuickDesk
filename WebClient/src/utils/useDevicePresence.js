import { ref, watch } from 'vue'
import { userSync } from '../api/userSync.js'

// 只在用户查看设备列表或屏幕墙时做周期校准，后台标签页恢复时立即检查缓存。
export function useDevicePresence(active) {
  const status = ref('')
  watch(active, (enabled, _, onCleanup) => {
    if (!enabled) {
      return
    }
    function update() {
      status.value = userSync.presenceStatus()
    }
    function check() {
      if (globalThis.document?.hidden) {
        return
      }
      update()
      userSync.refreshDevices({ ifStale: true })
    }
    update()
    const timer = setInterval(check, 60_000)
    userSync.addEventListener('presence-status', update)
    globalThis.document?.addEventListener('visibilitychange', check)
    onCleanup(() => {
      clearInterval(timer)
      userSync.removeEventListener('presence-status', update)
      globalThis.document?.removeEventListener('visibilitychange', check)
      status.value = ''
    })
  }, { immediate: true, flush: 'sync' })
  return status
}
