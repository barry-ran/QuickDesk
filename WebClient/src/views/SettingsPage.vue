<template>
  <div>
    <h2 class="page-title">{{ $t('settings.title') }}</h2>

    <div class="card">
      <div class="card-title">{{ $t('settings.network') }}</div>
      <div class="form-group">
        <label>{{ $t('settings.signalingServer') }}</label>
        <p class="card-subtitle">{{ $t('settings.signalingServerDesc') }}</p>
        <input v-model="serverUrl" class="form-input" type="text" :placeholder="$t('settings.signalingServerPlaceholder')" @change="saveServerUrl" />
      </div>
      <div class="form-group">
        <label for="iceTransportPolicy">{{ $t('settings.transport') }}</label>
        <p id="iceTransportHint" class="card-subtitle">{{ $t('settings.transportHint') }}</p>
        <select id="iceTransportPolicy" v-model="transport" class="form-input"
                aria-describedby="iceTransportHint" @change="saveTransport">
          <option value="all">{{ $t('settings.transportAuto') }}</option>
          <option value="relay">{{ $t('settings.transportRelay') }}</option>
        </select>
      </div>
    </div>

    <div class="card">
      <div class="card-title">{{ $t('settings.video') }}</div>
      <div class="form-group">
        <label>{{ $t('settings.videoCodec') }}</label>
        <p class="card-subtitle">{{ $t('settings.videoCodecDesc') }}</p>
        <select v-model="videoCodec" class="form-input" @change="saveCodec">
          <option value="AV1">AV1</option>
          <option value="VP9">VP9</option>
          <option value="VP8">VP8</option>
          <option value="H264">H264</option>
        </select>
      </div>
    </div>
  </div>
</template>

<script setup>
import { ref, inject } from 'vue'
import { useI18n } from 'vue-i18n'
import { userApi } from '../api/userApi'
import { readIceTransportPolicy, saveIceTransportPolicy } from '../../js/storage/ice-policy.js'

const { t } = useI18n()
const showToast = inject('showToast')

const serverUrl = ref(userApi.getServerUrl())
let savedTransport = readIceTransportPolicy()
const transport = ref(savedTransport)
const videoCodec = ref(localStorage.getItem('quickdesk_video_codec') || 'AV1')

function saveServerUrl() {
  const url = serverUrl.value.trim()
  if (userApi.isLoggedIn() && url !== userApi.getServerUrl()) {
    showToast(t('access.switchServer'), 'error')
    return
  }
  if (!userApi.isSecureServerUrl(url)) {
    showToast(t('settings.signalingServerMustUseWss'), 'error')
    return
  }
  localStorage.setItem('quickdesk_signaling_url', url)
  userApi.setBaseUrl(url)
  showToast(t('settings.signalingServerSaved'), 'info')
}

function saveTransport() {
  try {
    saveIceTransportPolicy(transport.value)
  } catch {
    transport.value = savedTransport
    showToast(t('settings.transportSaveFailed'), 'error')
    return
  }
  savedTransport = transport.value
  showToast(t('settings.transportSaved'), 'info')
}

function saveCodec() {
  localStorage.setItem('quickdesk_video_codec', videoCodec.value)
  showToast(t('settings.codecChanged', { codec: videoCodec.value }), 'info')
}
</script>
