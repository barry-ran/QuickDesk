import { computed, ref, shallowRef, onMounted, onBeforeUnmount } from 'vue'
import { onBeforeRouteLeave } from 'vue-router'
import { useI18n } from 'vue-i18n'
import { ElMessage, ElMessageBox } from 'element-plus'
import { getToken } from '../api/auth.js'

function copy(value) { return JSON.parse(JSON.stringify(value)) }

export function useConfig({read, decode, write, afterSave}) {
  const { t } = useI18n()
  const form = ref(null), baseline = shallowRef(null)
  const stamp = ref(''), loading = ref(false), saving = ref(false)
  const readOnly = ref(false)
  const error = ref(''), conflict = ref(false)
  const dirty = computed(()=>!!baseline.value && JSON.stringify(form.value)!==JSON.stringify(baseline.value))
  let alive = true

  function accept(data) {
    const next = decode(data)
    readOnly.value = data.can_edit === false
    baseline.value = copy(next)
    form.value = next
    stamp.value = data.updated_at && Date.parse(data.updated_at)>0 ? data.updated_at : ''
    conflict.value = false
    error.value = ''
  }
  async function confirmDiscard() {
    if (!dirty.value || !getToken()) return true
    try {
      await ElMessageBox.confirm(t('ops.leave'),t('ops.changed'),{
        type:'warning',confirmButtonText:t('ops.discard'),cancelButtonText:t('ops.stay')
      })
      return true
    } catch { return false }
  }
  async function load() {
    if (saving.value || loading.value || !(await confirmDiscard())) return
    loading.value=true
    try {
      const data=await read()
      if (alive) accept(data)
    } catch(e) {
      if (alive) error.value=e.status ? e.message : t('ops.configInvalid')
    } finally { loading.value=false }
  }
  function reset() {
    if (baseline.value && !saving.value) form.value=copy(baseline.value)
  }
  async function save(payload) {
    if (readOnly.value || !dirty.value || saving.value || loading.value || conflict.value || error.value) return
    saving.value=true
    try {
      if (stamp.value) payload.expected_updated_at = stamp.value
      let data
      try {
        data = await write(payload)
      } catch(e) {
        if (e.code!=='ADMIN_IP_EXCLUDED') throw e
        try {
          await ElMessageBox.confirm(t('ops.lockOut',{ip:form.value.client_ip || '—'}),t('settings.ipWhitelist'),{
            type:'warning',confirmButtonText:t('ops.saveExclusion'),cancelButtonText:t('common.cancel')
          })
        } catch { return }
        data = await write({...payload,confirm_ip_exclusion:true})
      }
      if (!alive) return
      accept(data)
      afterSave?.(data)
      ElMessage.success(t('ops.saved'))
    } catch(e) {
      if (e.code==='CONFIG_CHANGED') conflict.value=true
      else if (alive) ElMessage.error(t('ops.saveError') + ' · ' + e.message)
    } finally { saving.value=false }
  }
  function onUnload(e) {
    if (dirty.value && getToken()) { e.preventDefault(); e.returnValue='' }
  }
  onMounted(()=>{ window.addEventListener('beforeunload',onUnload); load() })
  onBeforeUnmount(()=>{ alive=false; window.removeEventListener('beforeunload',onUnload) })
  onBeforeRouteLeave(()=>!getToken() || (!saving.value && confirmDiscard()))
  return {form,readOnly,baseline,stamp,loading,saving,dirty,error,conflict,load,save,reset}
}
