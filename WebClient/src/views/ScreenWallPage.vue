<template>
  <section ref="root" class="screen-wall" :class="{ immersive, revealed, names: layout.showNames }"
           :aria-label="t('wall.title')" @pointermove="reveal" @pointerdown="reveal" @focusin="reveal">
    <div v-if="!scope" class="wall-empty">
      <h2>{{ t('wall.title') }}</h2>
      <p>{{ t(stale ? 'wall.reload' : auth.isLoggedIn ? 'wall.pending' : 'wall.login') }}</p>
      <button v-if="!auth.isLoggedIn && !stale" class="primary" @click="login()">{{ t('user.login') }}</button>
    </div>
    <template v-else>
      <div class="wall-tools" @pointerenter="overTools = true" @pointerleave="overTools = false; reveal()">
      <header v-if="!focus" class="wall-bar">
        <select class="groups" :value="work.active" :aria-label="t('wall.groupChoice')" :title="t('wall.switchWarning')"
                @change="changeGroup(Number($event.target.value))">
          <option v-for="(g, index) in work.groups" :key="index" :value="index">{{ g.name || t('wall.default') }}</option>
        </select>
        <button class="symbol" :aria-label="t('wall.manage')" :title="t('wall.manage')" @click="show('manage')">
          <svg viewBox="0 0 24 24"><path d="M3 6h18M3 12h12M3 18h10M19 13v8m-4-4h8"/></svg>
        </button>
        <button v-if="members.length" class="symbol" :title="t('wall.find')" :aria-label="t('wall.find')" @click="show('find')">
          <svg viewBox="0 0 24 24"><circle cx="10" cy="10" r="7"/><path d="M15 15l6 6"/></svg>
        </button>
        <span class="space"></span>
        <select data-testid="wall-grid" :value="layout.mode === 'fixed' ? layout.grid : layout.mode"
                :aria-label="t('wall.grid')" @change="chooseGrid($event.target)">
          <option value="auto">{{ t('wall.auto') }}</option>
          <option value="zoom">{{ t('wall.zoom') }}</option>
          <option v-for="([cols, rows], k) of fixedGrids" :key="k" :value="k">{{ cols }} × {{ rows }}</option>
          <option value="custom">{{ t('wall.custom') }}</option>
        </select>
        <input class="density" type="range" min="160" max="800" step="20" :value="layout.zoom"
               :aria-label="t('wall.scale')" :title="t('wall.scale')" @input="zoomTo(+$event.target.value)"/>
        <button class="symbol" data-testid="wall-settings" :aria-label="t('wall.settings')" :title="t('wall.settings')" @click="show('settings')">
          <svg viewBox="0 0 24 24"><path d="M2 7h6m5 0h9M2 17h11m5 0h4"/><circle cx="10.5" cy="7" r="2.5"/><circle cx="15.5" cy="17" r="2.5"/></svg>
        </button>
        <WallQuality :sessions="sessions"/>
        <button v-if="members.length" data-testid="wall-add" @click="show('add')">＋ {{ t('wall.add') }}</button>
        <button v-if="targets.length" data-testid="wall-start" class="primary" :title="t('wall.capacity')" @click="requestBatch(targets)">
          {{ checked.length ? t('wall.selected', { n: targets.length }) : t('wall.group') }}
        </button>
        <button v-if="canFullscreen" class="symbol" :title="t('wall.full')" :aria-label="t('wall.full')" @click="fullscreen">
          <svg viewBox="0 0 24 24"><path d="M3 9V3h6m6 0h6v6M3 15v6h6m6 0h6v-6"/></svg>
        </button>
        <button v-if="members.length" class="symbol" data-testid="wall-immersive" :title="immersiveLabel" :aria-label="immersiveLabel"
                :aria-pressed="immersive" @click="toggleImmersive">
          <svg viewBox="0 0 24 24"><rect x="2" y="4" width="20" height="14" rx="2"/><path d="M8 21h8M12 18v3"/></svg>
        </button>
      </header>
      <header v-else class="wall-bar">
        <button @click="leaveFocus">‹ {{ t('wall.back') }}</button>
        <button v-if="sessions.endpoint(focus)" data-testid="wall-takeover" :class="solo ? 'danger' : 'primary'"
                @mousedown.prevent @click="solo ? releaseSingle() : takeSingle()">
          {{ t(solo ? 'wall.release' : 'wall.takeover') }}
        </button>
        <button @click="toggleImmersive">{{ immersiveLabel }}</button>
        <span class="space"></span>
        <template v-if="members.length > 1">
          <button @click="step(-1)">{{ t('wall.previous') }}</button>
          <button @click="step(1)">{{ t('wall.next') }}</button>
          <button data-testid="wall-pin-focus" :aria-pressed="focusPinned" @click="focusPinned = !focusPinned; rotating = false">
            {{ t(focusPinned ? 'wall.unpinMain' : 'wall.pinMain') }}
          </button>
          <select v-model="layout.dock" class="dock" data-testid="wall-dock" :aria-label="t('wall.rail')">
            <option value="right">{{ t('wall.right') }}</option>
            <option value="bottom">{{ t('wall.bottom') }}</option>
          </select>
          <template v-if="stripPages > 1">
            <button :aria-label="t('wall.prevThumbs')" @click="shiftStrip(-1)">‹</button>
            <span>{{ stripStart + 1 }}/{{ stripPages }}</span>
            <button :aria-label="t('wall.nextThumbs')" @click="shiftStrip(1)">›</button>
          </template>
        </template>
      </header>

      <div v-show="members.length && !focus" class="wall-bar stats">
        <label><input type="checkbox" :disabled="!here.length" :checked="!!here.length && checkedHere === here.length"
                      :indeterminate="!!checkedHere && checkedHere < here.length" @change="selectPage"/>{{ t('wall.selectPage') }}</label>
        <select data-testid="wall-selection" :aria-label="t('wall.select')" :title="t('wall.selectionHelp')"
                @change="selectMany($event.target.value); $event.target.value = ''">
          <option value="" disabled selected>{{ t('wall.select') }}</option>
          <option v-for="kind in ['all', 'invert', 'online', 'failures', 'clear']" :key="kind" :value="kind">{{ t('wall.' + kind) }}</option>
        </select>
        <WallGroupControl :ids="checked" :catalog="catalog" :sessions="sessions" :scope="scope" :group-id="work.active"
                          :focus-id="focus" @pause-rotation="rotating = false"/>
        <template v-if="checked.length">
          <strong>{{ t('wall.selection', { n: checked.length }) }}</strong>
          <span v-if="otherCount">{{ t('wall.other', { n: otherCount }) }}</span>
          <span class="space"></span>
          <button v-if="selectedPreviews.length" @click="stopMany(selectedPreviews)">{{ t('wall.stopSelected', { n: selectedPreviews.length }) }}</button>
          <button @click="checked = []">{{ t('wall.clear') }}</button>
        </template>
        <template v-else>
          <strong>{{ t('wall.count', { n: members.length }) }}</strong>
          <span class="summary" :title="summary">{{ summary }}</span>
          <button v-if="problems.size" data-testid="wall-incidents" class="danger" @click="show('incidents')">
            {{ t('wall.incidents') }} · {{ problems.size }}
          </button>
          <span v-if="activeCount" :title="t('wall.scope')">{{ t('wall.active', { n: activeCount }) }}</span>
          <button v-if="retry.length" @click="requestBatch(retry)">{{ t('wall.retry') }}</button>
          <button v-if="activeCount" data-testid="wall-stop" @click="stopAll">{{ t('wall.stop') }}</button>
          <button v-if="fixed && (layout.hidden || here.length < size)" @click="layout.hidden = !layout.hidden">{{ t(layout.hidden ? 'wall.show' : 'wall.hide') }}</button>
          <span>{{ t('wall.readonly') }}</span>
        </template>
      </div>
      </div>
      <p v-if="error || presence || trustReadFailed" role="alert">
        {{ t(presence ? 'devices.' + presence : trustReadFailed ? 'errors.TRUST_READ_FAILED' : 'wall.loadError') }}
        <button @click="refresh">{{ t('devices.refresh') }}</button>
      </p>
      <p v-if="unsaved" role="alert">{{ t('wall.unsaved') }}</p>
      <div v-if="!members.length" class="wall-empty">
        <svg viewBox="0 0 24 24"><path d="M2 2h8v8H2zM14 2h8v8h-8zM2 14h8v8H2zM14 14h8v8h-8z"/></svg>
        <h2>{{ t('wall.noDevices') }}</h2>
        <p>{{ t('wall.hint') }}</p>
        <button class="primary" data-testid="wall-add" @click="show('add')">＋ {{ t('wall.add') }}</button>
      </div>
      <div v-else ref="surface" class="wall-surface" @wheel="wheel">
      <div class="wall-cells" :class="{ focused: !!focus }" :style="gridStyle" :data-columns="shape.columns" :data-rows="shape.rows"
           @pointerdown.capture="rotating = false; startBox($event)">
        <article v-for="{id, index, visible} in tiles" v-show="visible" :key="id ? 'id-' + id : 'slot-' + index"
                 :data-device="id" :data-state="id && state(id)" class="wall-tile"
                 :style="position(id)"
                 :class="{ checked: id && marked.includes(id), highlight: id && highlight === id, drop: dragging && dropIndex === index,
                           main: focus && id === focus, thumb: focus && id !== focus, pinned: pinnedIds.includes(id) }"
                 @dragover.prevent="dropIndex = index" @drop.prevent="moveDevice(dragging, index)">
          <template v-if="id">
            <div class="tile-head">
              <input v-if="!focus && !immersive" v-model="checked" type="checkbox" :value="id" :aria-label="title(id)"/>
              <span class="device-name" :title="title(id) + ' · ' + id + ' · ' + t(isLocked(id) ? 'wall.locked' : 'wall.drag')" :draggable="!focus && !isLocked(id)"
                    @dragstart="dragging = id; $event.dataTransfer.setData('text/plain', id)"
                    @dragend="dragging = ''; dropIndex = -1">{{ title(id) }}</span>
              <i :title="t('wall.' + state(id))"></i>
              <select v-if="sessions.displays(id).length > 1" class="display-select" :aria-label="t('wall.display')"
                      :value="sessions.display(id)" @change="changeDisplay(id, $event.target.value)">
                <option v-for="(screen, n) in sessions.displays(id)" :key="screen.mediaStreamId" :value="screen.mediaStreamId">
                  {{ t('wall.monitor', { n: n + 1 }) }}
                </option>
              </select>
              <button v-if="state(id) === 'live' && canControl(id)" class="take-control" @click="control(id)">{{ t('wall.control') }}</button>
              <button class="more" :title="t('wall.more')" :aria-label="t('wall.more')" @click="show('more', id)">•••</button>
            </div>
            <div v-frame class="preview" :data-frame="id" :title="title(id) + ' · ' + t('wall.enlarge')" :aria-label="title(id)" tabindex="0"
                 @click.self="clickTile(id, $event)" @dblclick.self="expand(id, $event)" @keydown.enter.self="expand(id, $event)"
                 @keydown.space.self.prevent="pick(id, {ctrlKey: true})">
              <video v-if="stream(id)" v-wall-cursor="solo === id ? sessions.cursor(id) : null" :key="stream(id).id" v-show="state(id) === 'live'" :class="{ operating: solo === id }"
                     :srcObject.prop="stream(id)" autoplay playsinline muted tabindex="-1"
                     @resize="observeRatio(id, $event.target)"
                     @loadeddata="observeRatio(id, $event.target); firstFrame(id, $event.target.srcObject, $event.target)"
                     @error="mediaError(id, $event.target.srcObject)"/>
              <div v-if="sessions.recovering(id)" class="refresh-cover">
                <span>{{ t(sessions.freshTimeout(id) ? 'wall.refreshTimeout' : 'wall.resuming') }}</span>
                <button v-if="sessions.freshTimeout(id)" @click="sessions.retryFrame(id)">{{ t('wall.retryOne') }}</button>
              </div>
              <span v-else-if="sessions.iceLost(id) || sessions.ageSeconds(id) > 10" class="age"
                    :class="{ problem: sessions.iceLost(id) }">
                {{ healthLabel(id) }}
              </span>
              <template v-if="state(id) !== 'live'">
                <svg v-if="state(id) === 'idle' || state(id) === 'offline'" class="idle-display"
                     aria-hidden="true" viewBox="0 0 32 32" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round">
                  <rect x="3" y="5" width="26" height="18" rx="2.5"/>
                  <path d="M16 23v4m-5 0h10"/>
                  <path v-if="state(id) === 'offline'" d="M13 11l6 6m0-6l-6 6"/>
                </svg>
                <span>{{ t(loading && state(id) === 'unavailable' ? 'wall.pending' : 'wall.' + state(id)) }}</span>
                <button v-if="!['offline','signedOut','unavailable','unknown','noPreview'].includes(state(id))" @click="action(id)">
                  {{ t(active(id) ? 'user.cancel' : state(id) === 'auth' ? 'wall.enterCode' : state(id) === 'idle' ? 'wall.connect' : 'wall.retryOne') }}
                </button>
              </template>
            </div>
          </template>
          <button v-else class="vacant" :aria-label="t('wall.add')" @click="show('add', '', index)">
            <small>{{ String(index + 1).padStart(2, '0') }}</small>＋
          </button>
        </article>
        <div v-if="rectangle" class="marquee" :style="rectangle"></div>
        <div v-for="s in splitters" :key="String(s.x) + s.index" class="splitter" role="separator" tabindex="0"
             :class="s.x ? 'column' : 'row'" :style="s.style" :aria-label="t(s.x ? 'wall.colSize' : 'wall.rowSize')"
             :aria-orientation="s.x ? 'vertical' : 'horizontal'" :aria-valuenow="Math.round(s.sizes[s.index])"
             :aria-valuemin="Math.round(s.min)" :aria-valuemax="Math.round(s.sizes[s.index] + s.sizes[s.index + 1] - s.min)"
             @pointerdown.prevent="startResize($event, s)" @pointermove="onResize" @lostpointercapture="stopResize"
             @keydown.left.up.prevent="adjust(s, -12)" @keydown.right.down.prevent="adjust(s, 12)" @dblclick="resetSplits"></div>
      </div>
      </div>
      <footer v-if="focus ? members.length > 1 && !focusPinned : pages > 1" class="wall-bar">
        <button v-if="!checked.length" :title="t('wall.noAuto')" @click="rotating = !rotating">{{ rotating ? t('wall.pause') : t(focus ? 'wall.rotateFocus' : 'wall.rotate', { n: layout.seconds }) }}</button>
        <span class="space"></span>
        <template v-if="!focus">
        <button data-testid="wall-prev" :disabled="!page" @click="step(-1)">{{ t('wall.prevPage') }}</button>
        <span>{{ t('wall.page', { page: page + 1, total: pages }) }}</span>
        <button data-testid="wall-next" :disabled="page + 1 >= pages" @click="step(1)">{{ t('wall.nextPage') }}</button>
        </template>
      </footer>

      <dialog ref="dialog" aria-labelledby="wall-dialog-title" @cancel.prevent="close" @click.self="close">
        <form v-if="mode" @submit.prevent>
          <h3 id="wall-dialog-title">{{ t('wall.' + mode) }}</h3>
          <template v-if="mode === 'incidents'">
            <p v-if="!problems.size">{{ t('wall.resolved') }}</p>
            <div class="wall-picker">
              <div v-for="id in problems" :key="id" class="wall-bar">
                <button type="button" @click="locate(id)">{{ title(id) }} · {{ id }}</button>
                <strong>{{ incident(id) }}</strong>
                <button v-if="retryable(id) || state(id) === 'auth'" type="button" @click="locate(id); action(id)">
                  {{ t(state(id) === 'auth' ? 'wall.enterCode' : 'wall.retryOne') }}
                </button>
                <button v-if="state(id) === 'live'" type="button" @click="locate(id); sessions.retryFrame(id)">
                  {{ t('wall.retryOne') }}
                </button>
              </div>
            </div>
            <button v-if="retry.length" type="button" @click="close(); requestBatch(retry)">{{ t('wall.retry') }} · {{ retry.length }}</button>
          </template>
          <template v-else-if="mode === 'settings'">
            <label>{{ t('wall.scale') }} · {{ layout.zoom }} px
              <input type="range" min="160" max="800" step="20" :value="layout.zoom" @input="zoomTo(+$event.target.value)"/>
            </label>
            <p>{{ t('wall.scaleHint') }}</p>
            <div class="wall-bar">
              <button type="button" @click="show('custom')">{{ t('wall.custom') }}</button>
              <button type="button" @click="resetSplits">{{ t('wall.equal') }}</button>
              <button type="button" @click="setGrid('auto')">{{ t('wall.auto') }}</button>
            </div>
            <label><input type="checkbox" v-model="layout.locked"/>{{ t('wall.lockAll') }}</label>
            <label><input type="checkbox" v-model="layout.showNames"/>{{ t('wall.names') }}</label>
            <label>{{ t('wall.interval') }}
              <input type="number" min="3" max="300" :value="layout.seconds"
                     @change="$event.target.value = layout.seconds = clamp(Math.round(+$event.target.value), 3, 300)"/>
            </label>
            <label><input type="checkbox" v-model="layout.pauseOnError"/>{{ t('wall.pauseOnError') }}</label>
            <p>{{ t('wall.selectionHelp') }}</p>
          </template>
          <template v-else-if="mode === 'custom'">
            <label>{{ t('wall.columns') }}<input v-model.number="customColumns" min="1" max="6" type="number"/></label>
            <label>{{ t('wall.rows') }}<input v-model.number="customRows" min="1" max="6" type="number"/></label>
            <p>{{ t('wall.capacity') }}</p>
          </template>
          <template v-else-if="mode === 'add' || mode === 'find'">
            <input v-model="query" autofocus type="search" :placeholder="t('wall.search')" :aria-label="t('wall.search')"
                   @keydown.enter.prevent="mode === 'find' && locate(candidates[0])"/>
            <div class="wall-picker">
              <p v-if="!candidates.length">{{ t(loading ? 'wall.pending' : query ? 'wall.noMatch' : 'wall.noMore') }}</p>
              <template v-for="id in candidates" :key="id">
                <label v-if="mode === 'add'">
                  <input v-model="chosen" type="checkbox" :value="id"/>
                  <span>{{ title(id) }} <small>{{ id }}</small></span>
                  <small v-if="['offline','signedOut','unknown','noPreview'].includes(state(id))">{{ t('wall.' + state(id)) }}</small>
                  <small v-else-if="catalog.get(id)?.account">{{ t('access.account') }}</small>
                  <small v-else-if="catalog.get(id)?.trust?.role">{{ t('access.trusted') }}</small>
                </label>
                <button v-else type="button" @click="locate(id)">{{ title(id) }} · {{ id }}</button>
              </template>
            </div>
          </template>
          <template v-else-if="mode === 'capacityTitle'">
            <p>{{ t('wall.capacityDetail', { total: activeCount + chosen.length, n: chosen.length }) }}</p>
            <p>{{ sessions.quality.mbps ? t('wall.budget', { n: sessions.quality.mbps }) : t('wall.noBudget') }}</p>
            <div class="wall-picker">
              <p v-for="id in chosen" :key="id">{{ title(id) }} · {{ id }}</p>
            </div>
          </template>
          <template v-else-if="mode === 'manage'">
            <p>{{ t('wall.switchWarning') }}</p>
            <button v-for="kind in ['new','copy','rename','delete']" :key="kind" type="button"
                    :disabled="['new','copy'].includes(kind) ? work.groups.length >= 24 : work.active === 0"
                    @click="show(kind)">{{ t('wall.' + kind) }}</button>
          </template>
          <template v-else-if="['new','copy','rename'].includes(mode)">
            <input v-model="input" autofocus maxlength="32" :placeholder="t('wall.name')" :aria-label="t('wall.name')" @keydown.enter.prevent="saveGroup"/>
            <p v-if="input && !validName" role="alert">{{ t('wall.invalid') }}</p>
          </template>
          <p v-else-if="mode === 'delete'">{{ t('wall.deleteHint', { name: group.name }) }}</p>
          <template v-else-if="mode === 'more'">
            <p>{{ title(target) }} · {{ target }}</p>
            <label v-if="sessions.displays(target).length > 1">
              {{ t('wall.display') }}
              <select class="display-detail" :value="sessions.display(target)"
                      @change="changeDisplay(target, $event.target.value)">
                <option v-for="(screen, n) in sessions.displays(target)" :key="screen.mediaStreamId" :value="screen.mediaStreamId">
                  {{ screen.displayName || t('wall.monitor', { n: n + 1 }) }}
                  {{ screen.width && screen.height ? screen.width + ' × ' + screen.height : '' }}
                </option>
              </select>
            </label>
            <div v-if="metrics && state(target) === 'live'" class="metrics">
              <p>{{ healthLabel(target) }} · {{ t(metrics.extended ? 'wall.withHeartbeat' : 'wall.withStats') }}</p>
              <small>{{ t('wall.receipt.' + sessions.receipt(target)) }}</small>
              <button v-if="sessions.receipt(target) === 'unconfirmed' || sessions.freshTimeout(target)" type="button"
                      @click="sessions.retryFrame(target); close()">{{ t('wall.retryOne') }}</button>
              <small v-if="metrics.enable">{{ t('wall.plan', { width: metrics.width, height: metrics.height, fps: metrics.fps }) }}
                {{ metrics.bps ? ' · ' + (metrics.bps / 1e6).toFixed(2) + ' Mbps' : '' }}</small>
              <small v-if="Number.isFinite(metrics.measured)">{{ t('wall.actual', { n: (metrics.measured / 1e6).toFixed(2) }) }}</small>
              <small v-if="Number.isFinite(metrics.rtt)">{{ t('wall.rtt', { n: Math.round(metrics.rtt) }) }}</small>
            </div>
            <button v-if="!focus" type="button" @click="locate(target, true)">{{ t('wall.expand') }}</button>
            <button v-if="state(target) === 'live' && canControl(target)" class="primary" type="button" @click="controlFromMenu">{{ t('wall.control') }}</button>
            <button v-if="active(target)" type="button" @click="stop(target); close()">{{ t('wall.stopOne') }}</button>
            <button v-if="!layout.locked" type="button" @click="togglePin(target); close()">
              {{ t(pinnedIds.includes(target) ? 'wall.unlock' : 'wall.lock') }}
            </button>
            <select v-if="!focus" :disabled="isLocked(target)" :value="moveTo" :aria-label="t('wall.position')" @change="moveDevice(target, Number($event.target.value))">
              <option v-for="index in pageIndices" :key="index" :value="index" :disabled="isLocked(slots[index])">{{ t('wall.move', { n: index + 1 }) }}</option>
            </select>
            <button class="danger" type="button" :disabled="isLocked(target)" @click="removeDevice">{{ t('wall.remove') }}</button>
          </template>
          <template v-else>
            <p>{{ title(target) }} · {{ target }}</p>
            <input v-model="input" autofocus type="password" autocomplete="off" :placeholder="t('wall.enterCode')"
                   :aria-label="t('wall.enterCode')" @keydown.enter.prevent="input.trim() && submitCode()"/>
            <small>{{ t('wall.oneTime') }}</small>
          </template>
          <div class="wall-bar">
            <span class="space"></span>
            <button type="button" @click="close">{{ t(mode === 'settings' ? 'wall.done' : 'user.cancel') }}</button>
            <button v-if="mode === 'custom'" class="primary" :disabled="!validGrid" @click="setGrid('custom'); close()">{{ t('account.save') }}</button>
            <button v-if="mode === 'add'" data-testid="wall-submit" class="primary" :disabled="!chosen.length" @click="addDevices">
              {{ t('wall.confirmAdd', { n: chosen.length }) }}
            </button>
            <button v-else-if="['new','copy','rename'].includes(mode)" class="primary" :disabled="!validName" @click="saveGroup">{{ t('account.save') }}</button>
            <button v-else-if="mode === 'capacityTitle'" class="primary" @click="begin(chosen); close()">{{ t('wall.connect') }}</button>
            <button v-else-if="mode === 'delete'" class="danger" @click="deleteGroup">{{ t('wall.delete') }}</button>
            <button v-else-if="['enterCode','control'].includes(mode)" class="primary" :disabled="!input.trim()" @click="submitCode">{{ t('wall.connect') }}</button>
          </div>
        </form>
      </dialog>
    </template>
  </section>
</template>

<script setup>
import { computed, inject, nextTick, onBeforeUnmount, ref, watch } from 'vue'
import { useI18n } from 'vue-i18n'
import WallQuality from '../components/WallQuality.vue'
import WallGroupControl from '../components/WallGroupControl.vue'
import { userApi } from '../api/userApi'
import { userSync } from '../api/userSync'
import { useWallCatalog } from '../utils/wallCatalog'
import { accountTicket, trustedTicket } from '../api/deviceAccess.js'
import { useBrowserTrust } from '../utils/useBrowserTrust.js'
import { useWallSessions } from '../utils/useWallSessions'
import { addToWall, fixedGrids, readWall, removeSlot, saveWall, swapSlots, wallKey, wallLayout } from '../utils/wallWorkspace'
import { clamp, pageSize } from '../utils/wallGeometry'
import { useWallDisplay } from '../utils/useWallDisplay'
import { useWallSelection } from '../utils/useWallSelection'
import { matchesReview, reviewMember, startGroupInput } from '../utils/wallGroupInput'
import { vWallCursor } from '../utils/wallCursor.js'
import { openRemoteSession } from '../utils/remoteLauncher'

const { t } = useI18n()
const auth = inject('authState')
const login = inject('showLogin')
const toast = inject('showToast')
const root = ref(null)
const dialog = ref(null)
const stale = ref(false)
const scope = computed(() => auth.isLoggedIn && !stale.value
  ? wallKey(userApi.getServerUrl(), auth.userInfo?.id) : '')
const work = ref(readWall(scope.value, true))
const group = computed(() => work.value.groups[work.value.active])
const slots = computed(() => group.value.slots)
const members = computed(() => slots.value.filter(Boolean))
const layout = computed(() => group.value.layout)
const fixed = computed(() => ['fixed', 'custom'].includes(layout.value.mode))
const size = computed(() => pageSize(layout.value))
const customColumns = ref(3)
const customRows = ref(2)
const validGrid = computed(() => [customColumns.value, customRows.value].every(v => Number.isInteger(v) && v >= 1 && v <= 6))
const indices = computed(() => {
  const preserve = fixed.value || layout.value.locked || layout.value.pins.length > 0
  return slots.value.map((id, i) => i).filter(i => preserve || slots.value[i])
})
const page = ref(0)
const pages = computed(() => Math.max(1, Math.ceil(indices.value.length / size.value)))
const startAt = computed(() => page.value * size.value)
const pageIndices = computed(() => fixed.value
  ? Array.from({ length: size.value }, (_, i) => startAt.value + i)
  : indices.value.slice(startAt.value, startAt.value + size.value))
const here = computed(() => pageIndices.value.map(i => slots.value[i]).filter(Boolean))
const slotsOnPage = computed(() => layout.value.hidden && here.value.length
  ? here.value : pageIndices.value.map(i => slots.value[i] || ''))
const focus = ref('')
const focusPinned = ref(false)
const immersive = ref(false)
const revealed = ref(false)
const overTools = ref(false)
const immersiveLabel = computed(() => t(immersive.value ? 'wall.exitImmersive' : 'wall.immersive'))
const { checked, marked, highlight, checkedHere, otherCount, selectPage, pick, rectangle, startBox, cancelBox } =
  useWallSelection(members, here, focus)
const { surface, vFrame, sizes, observeRatio, ratios, visibleIds, pinnedIds, secondaryIds,
  gridStyle, position, splitters, startResize, onResize, stopResize, adjust, resetSplits,
  stripPages, stripStart, shiftStrip, shape } = useWallDisplay(layout, focus, members, here, immersive, slotsOnPage)
const rotating = ref(false)
const dragging = ref('')
const dropIndex = ref(-1)
const mode = ref('')
const target = ref('')
const preferred = ref(-1)
const moveTo = ref(-1)
const query = ref('')
const chosen = ref([])
const input = ref('')
const unsaved = ref(false)
const browserTrust = useBrowserTrust(auth)
const trustReadFailed = browserTrust.failed
const { catalog, loading, error, refresh, online, presence } = useWallCatalog(scope, browserTrust)
const sessions = useWallSessions(catalog, members, scope, {
  visibleIds, focusId: focus, pinnedIds, immersive, secondaryIds, sizes,
})
const { state, start, stop, stopMany, stopAll, stream, firstFrame, mediaError } = sessions
const metrics = computed(() => sessions.details(target.value))
const solo = ref('')
let singleInput, singleAttempt = 0
function releaseSingle() {
  singleAttempt++
  singleInput?.stop()
  singleInput = null
  if (solo.value) sessions.releaseControl([solo.value])
  solo.value = ''
}
async function takeSingle() {
  const id = focus.value
  const video = root.value.querySelector('.wall-tile.main video')
  const row = reviewMember(id, sessions.endpoint)
  if (!row || !video || video.srcObject !== row.stream) return
  rotating.value = false
  const attempt = ++singleAttempt
  solo.value = id
  const authorized = await sessions.acquireControl([id])
  if (attempt !== singleAttempt) return
  if (!authorized || focus.value !== id || !matchesReview([row], sessions.endpoint, true)) {
    releaseSingle()
    return toast(t('wall.controlError'), 'error')
  }
  video.focus({ preventScroll: true })
  singleInput = startGroupInput(video, [row], id, sessions.endpoint, () => {
    singleInput = null
    releaseSingle()
  }, true)
}
watch([focus, () => solo.value && sessions.endpoint(solo.value)], ([id, endpoint]) => {
  if (solo.value && (solo.value !== id || !endpoint || singleInput && !singleInput.audit())) releaseSingle()
}, { flush: 'sync' })
window.addEventListener('blur', releaseSingle)
function healthLabel(id) {
  const health = sessions.health(id)
  if (health === 'unknown') return t('wall.age', { n: sessions.ageSeconds(id) })
  return health ? t('wall.' + health) : ''
}
function changeDisplay(id, screen) {
  releaseSingle()
  rotating.value = false
  cancelControl()
  ratios.value.delete(id)
  sessions.selectDisplay(id, screen)
}
const title = id => catalog.value.get(id)?.name || id
const active = id => ['connecting', 'queued', 'waiting', 'live'].includes(state(id))
const retryable = id => ['failed', 'timeout', 'serviceError', 'relayUnavailable', 'accountError', 'trustError'].includes(state(id))
const activeCount = computed(() => members.value.filter(active).length)
const selectedPreviews = computed(() => checked.value.filter(active))
const retry = computed(() => members.value.filter(retryable))
const targets = computed(() => (checked.value.length ? checked.value : members.value)
  .filter(id => state(id) === 'idle' || retryable(id)))
const summary = computed(() => {
  const counts = new Map()
  for (const id of members.value) {
    const status = state(id)
    const key = status === 'waiting' ? 'connecting' : status === 'timeout' || status === 'limited' ? 'failed' : status
    counts.set(key, (counts.get(key) || 0) + 1)
  }
  return [...counts].map(([key, n]) => t('wall.' + key) + ' ' + n).join(' · ')
})
const isLocked = id => layout.value.locked || pinnedIds.value.includes(id)
function togglePin(id) {
  layout.value.pins = pinnedIds.value.includes(id) ? pinnedIds.value.filter(other => other !== id) : pinnedIds.value.concat(id)
}
// A display change replaces the video node, while ordinary paging, dragging
// and focus changes preserve the existing streams and their frame callbacks.
const tiles = computed(() => {
  const cells = []
  const visibleIndices = new Set(focus.value
    ? [focus.value, ...secondaryIds.value].map(id => slots.value.indexOf(id))
    : pageIndices.value.filter(i => slots.value[i] || !layout.value.hidden || !here.value.length))
  for (let index = 0; index < Math.max(slots.value.length, startAt.value + size.value); index++) {
    const id = slots.value[index] || ''
    const visible = visibleIndices.has(index)
    if (visible || (id && stream(id))) cells.push({ id, index, visible: !!visible })
  }
  return cells
})
const candidates = computed(() => {
  const term = query.value.trim().toLowerCase()
  const ids = mode.value === 'find' ? members.value : [...catalog.value.keys()].filter(id => !members.value.includes(id))
  return ids.filter(id => (title(id) + ' ' + id).toLowerCase().includes(term))
})
const validName = computed(() => {
  const name = input.value.trim().toLowerCase()
  return name && !work.value.groups.some((g, i) =>
    (mode.value !== 'rename' || i !== work.value.active) && (g.name || t('wall.default')).toLowerCase() === name)
})

function close() {
  dialog.value?.close()
  mode.value = input.value = target.value = query.value = ''
  chosen.value = []
}
async function show(kind, id = '', slot = -1) {
  rotating.value = false
  if (kind === 'custom') {
    customColumns.value = layout.value.columns
    customRows.value = layout.value.rows
  }
  mode.value = kind
  input.value = kind === 'rename' ? group.value.name : ''
  target.value = id
  preferred.value = slot
  moveTo.value = slots.value.indexOf(id)
  query.value = ''
  chosen.value = []
  await nextTick()
  if (!dialog.value?.open && mode.value) dialog.value?.showModal()
  dialog.value?.querySelector('[autofocus]')?.focus()
}
function resetView() {
  close()
  cancelBox()
  stopAll()
  rotating.value = false
  focusPinned.value = false
  immersive.value = false
  ratios.value.clear()
  checked.value = []
  focus.value = highlight.value = dragging.value = ''
  page.value = 0
  dropIndex.value = -1
}
watch(scope, key => {
  resetView()
  work.value = readWall(key, true)
  unsaved.value = false
}, { flush: 'sync' })
watch(work, layout => {
  if (scope.value) unsaved.value = !saveWall(scope.value, layout)
}, { deep: true, flush: 'post' })

function changeGroup(index) {
  if (work.value.active === index) return
  resetView()
  work.value.active = index
}
function saveGroup() {
  if (!validName.value) return
  const name = input.value.trim()
  if (mode.value === 'rename') group.value.name = name
  else {
    if (work.value.groups.length >= 24) return
    const copied = mode.value === 'copy'
    const copyLayout = copied ? wallLayout(layout.value, slots.value) : wallLayout()
    work.value.groups.push({ name, slots: copied ? slots.value.slice() : [], layout: copyLayout })
    changeGroup(work.value.groups.length - 1)
  }
  close()
}
function deleteGroup() {
  const old = work.value.active
  if (!old) return
  changeGroup(0)
  work.value.groups.splice(old, 1)
}
function locate(id, zoom = false) {
  const index = indices.value.indexOf(slots.value.indexOf(id))
  if (!id || index < 0) return
  rotating.value = false
  highlight.value = id
  page.value = Math.floor(index / size.value)
  focus.value = zoom ? id : ''
  if (!zoom) focusPinned.value = false
  close()
  nextTick(() => root.value?.querySelector('.highlight')?.scrollIntoView({ block: 'nearest' }))
}
function leaveFocus() {
  locate(focus.value)
}
function clickTile(id, event) {
  if (!focus.value) return pick(id, event)
  if (focus.value !== id && !focusPinned.value) locate(id, true)
}
function expand(id, event) {
  if (event.ctrlKey || event.shiftKey || event.metaKey || (focus.value && focus.value !== id && focusPinned.value)) return
  if (focus.value === id) leaveFocus()
  else locate(id, true)
}
function addDevices() {
  const ids = chosen.value.filter(id => catalog.value.has(id))
  const result = addToWall(slots.value, ids, size.value, page.value, preferred.value)
  if (result.first < 0) return
  group.value.slots = result.slots
  locate(result.slots[result.first])
}
function removeDevice() {
  const id = target.value
  if (isLocked(id)) return
  checked.value = checked.value.filter(item => item !== id)
  group.value.slots = removeSlot(slots.value, slots.value.indexOf(id))
  page.value = Math.min(page.value, pages.value - 1)
  focus.value = ''
  focusPinned.value = false
  close()
}
function moveDevice(id, to) {
  if (!id || !members.value.includes(id) || isLocked(id) || isLocked(slots.value[to]) || focus.value) return
  group.value.slots = swapSlots(slots.value, slots.value.indexOf(id), to, size.value)
  locate(id)
}
function chooseGrid(select) {
  const value = select.value
  if (value === 'custom') {
    select.value = layout.value.mode === 'fixed' ? layout.value.grid : layout.value.mode
    show('custom')
  } else setGrid(value)
}
function setGrid(value) {
  const anchor = here.value.includes(highlight.value) ? highlight.value : here.value[0]
  rotating.value = false
  const l = layout.value
  l.mode = fixedGrids[value] ? 'fixed' : value
  if (l.mode === 'fixed') work.value.gridSize = l.grid = Number(value)
  if (l.mode === 'custom') {
    l.columns = customColumns.value
    l.rows = customRows.value
  }
  l.hidden = false
  resetSplits()
  page.value = Math.max(0, Math.floor(indices.value.indexOf(slots.value.indexOf(anchor)) / size.value))
  if (surface.value) surface.value.scrollTop = 0
}
function zoomTo(width) {
  if (focus.value) return
  layout.value.zoom = clamp(width, 160, 800)
  setGrid('zoom')
}
function wheel(event) {
  if (!(event.ctrlKey || event.metaKey) || focus.value || !event.deltaY) return
  event.preventDefault()
  zoomTo(layout.value.zoom - Math.sign(event.deltaY) * 40)
}
function step(direction) {
  rotating.value = false
  if (focus.value) {
    const ids = members.value
    locate(ids[(ids.indexOf(focus.value) + direction + ids.length) % ids.length], true)
  } else page.value = Math.min(pages.value - 1, Math.max(0, page.value + direction))
}
function selectMany(kind) {
  rotating.value = false
  const current = new Set(checked.value)
  checked.value = members.value.filter(id => {
    if (kind === 'invert') return !current.has(id)
    if (kind === 'online') return online.value.has(id) || state(id) === 'live'
    if (kind === 'failures') return retryable(id) || state(id) === 'limited'
    return kind === 'all'
  })
}
watch(page, () => { if (surface.value) surface.value.scrollTop = 0 })
watch([checked, pages, focus], () => {
  if (checked.value.length || (!focus.value && pages.value < 2)) rotating.value = false
})
watch([rotating, () => layout.value.seconds], ([enabled, seconds], _, clean) => {
  if (!enabled) return
  const timer = setInterval(() => {
    if (document.hidden || !rotating.value) return
    if (focus.value) {
      const id = members.value[(members.value.indexOf(focus.value) + 1) % members.value.length]
      focus.value = highlight.value = id
      page.value = Math.floor(indices.value.indexOf(slots.value.indexOf(id)) / size.value)
    } else page.value = (page.value + 1) % pages.value
  }, seconds * 1000)
  clean(() => clearInterval(timer))
})
function incident(id) {
  const status = state(id)
  if (status === 'unavailable' && loading.value) return ''
  if (retryable(id) || ['offline', 'signedOut', 'auth', 'limited', 'unavailable', 'unknown', 'noPreview'].includes(status)) return t('wall.' + status)
  if (sessions.iceLost(id)) return healthLabel(id)
  if (sessions.freshTimeout(id)) return t('wall.refreshTimeout')
  if (sessions.receipt(id) === 'unconfirmed') return t('wall.receipt.unconfirmed')
  return ''
}
const problems = computed(() => new Set(members.value.filter(incident)))
watch(problems, (current, previous) => {
  if (!rotating.value || !layout.value.pauseOnError) return
  const id = [...current].find(id => !previous.has(id))
  if (id) {
    locate(id, !!focus.value)
    toast(t('wall.pausedFor', { name: title(id) }), 'error')
  }
})
let revealTimer
function reveal() {
  if (!immersive.value) return
  revealed.value = true
  clearTimeout(revealTimer)
  revealTimer = setTimeout(() => {
    if (!overTools.value && !mode.value && !document.querySelector('dialog[open]')) revealed.value = false
  }, 2400)
}
function toggleImmersive() {
  immersive.value = !immersive.value
  checked.value = []
  overTools.value = false
  revealed.value = false
  if (immersive.value) reveal()
}

function requestBatch(ids) {
  if (ids.length < 2 || activeCount.value + ids.length <= 8) return begin(ids)
  show('capacityTitle')
  chosen.value = ids.slice()
}
function begin(ids, code = '') {
  rotating.value = false
  for (const id of ids) start(id, code)
}
function action(id) {
  if (state(id) === 'auth') show('enterCode', id)
  else if (active(id)) stop(id)
  else begin([id])
}
let controlAttempt
function canControl(id) {
  const device = catalog.value.get(id)
  return !!device && !device.offline && !device.unknown && !sessions.recovering(id) &&
    (!device.trust || device.trust.role === 'control')
}
async function control(id, manualCode = '') {
  const device = catalog.value.get(id)
  if (controlAttempt || !canControl(id)) return
  const { account, trust } = device
  if (manualCode && (account || trust)) return
  const accessCode = manualCode || device.accessCode
  if (!accessCode && !account && !trust) return show('control', id)
  const streamId = sessions.display(id)
  const display = sessions.displays(id).find(screen => screen.mediaStreamId === streamId)
  const request = controlAttempt = new AbortController()
  function current() {
    const row = catalog.value.get(id)
    return !request.signal.aborted && members.value.includes(id) && canControl(id) &&
      state(id) === 'live' && sessions.display(id) === streamId &&
      row.account === account && row.trust?.key === trust?.key && row.accessCode === device.accessCode
  }
  const report = userSync.trackConnection(id)
  function onFailure(code) {
    report(code)
    const known = ['HOST_OFFLINE', 'SERVICE_UNAVAILABLE', 'PRESENCE_UNAVAILABLE', 'NETWORK_ERROR',
      'TRUST_INVALID', 'TRUST_MISSING', 'TRUST_STORAGE', 'TRUST_SCOPE']
    const fallback = account ? 'wall.accountError' : trust ? 'wall.trustError' : 'wall.controlError'
    toast(t(known.includes(code) ? 'errors.' + code : fallback), 'error')
  }
  try {
    if (account || trust) {
      const grant = account ? await accountTicket(userApi,id,'control',request.signal)
        : await trustedTicket(userApi,id,trust.key,'control',request.signal)
      if (!current()) return
      if (!openRemoteSession({ deviceId:id, ...grant, display, report, remoteOs:device.remoteOs, separateWindow:true }))
        toast(t('wall.controlError'),'error')
      return
    }
    const result = await userApi.verifyAccessCode(id, accessCode, { signal: request.signal })
    if (!current()) return
    if (result.ok && result.data?.signal_token) {
      const opened = openRemoteSession({
        deviceId: id, signalToken: result.data.signal_token, accessCode, report,
        remoteOs: device.remoteOs, display, separateWindow: true, inviteRole: result.data.invite_role,
      })
      if (!opened) toast(t('wall.controlError'), 'error')
    } else if (result.code === 'INVALID_CODE') {
      toast(t('wall.controlError'), 'error')
      show('control', id)
    } else onFailure(result.code)
  } catch (error) {
    if (!request.signal.aborted) onFailure(error.message)
  } finally {
    if (request === controlAttempt) controlAttempt = null
  }
}
function controlFromMenu() {
  const id = target.value
  close()
  control(id)
}
function cancelControl() {
  controlAttempt?.abort()
  controlAttempt = null
}
watch([scope, group], cancelControl, { flush: 'sync' })
function submitCode() {
  if (mode.value === 'control') control(target.value, input.value.trim())
  else begin([target.value], input.value.trim())
  close()
}
async function fullscreen() {
  try {
    if (document.fullscreenElement) await document.exitFullscreen()
    else await root.value.requestFullscreen()
  } catch { /* Fullscreen can be disabled by an embedding page. */ }
}
const canFullscreen = document.fullscreenEnabled
function onKey(event) {
  if (!scope.value || mode.value || event.defaultPrevented || document.querySelector('dialog[open],.dialog-overlay,.user-menu-overlay')) return
  if (event.key === 'Escape') {
    if (rectangle.value) cancelBox()
    else if (immersive.value) toggleImmersive()
    else if (focus.value) leaveFocus()
    else if (checked.value.length) checked.value = []
    else rotating.value = false
  } else if ((event.ctrlKey || event.metaKey) && !focus.value && ['+', '=', '-', '0'].includes(event.key)) {
    event.preventDefault()
    if (event.key === '0') setGrid('auto')
    else zoomTo(layout.value.zoom + (event.key === '-' ? -40 : 40))
  } else if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === 'a' && !focus.value &&
             !event.target.closest('input:not([type=checkbox]),textarea,[contenteditable=true]')) {
    event.preventDefault()
    cancelBox()
    if (event.shiftKey) checked.value = here.value.slice()
    else selectMany('all')
  } else if (event.key.toLowerCase() === 'i' && !event.ctrlKey && !event.metaKey && members.value.length &&
             !event.target.closest('input,select,textarea')) {
    event.preventDefault()
    toggleImmersive()
  } else if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === 'f') {
    event.preventDefault()
    show('find')
  } else if (['PageUp', 'PageDown'].includes(event.key) && !event.target.closest('select,input')) {
    event.preventDefault()
    step(event.key === 'PageDown' ? 1 : -1)
  }
}
function checkAccount(event) {
  if (!scope.value) return
  if (!event.key || ['quickdesk_signaling_url', 'quickdesk_user_info', 'quickdesk_user_access_token'].includes(event.key)) {
    if (!userApi.isLoggedIn() || wallKey(userApi.getServerUrl(), userApi.getUserInfo()?.id) !== scope.value)
      stale.value = true
  }
}
window.addEventListener('storage', checkAccount)
window.addEventListener('keydown', onKey)
onBeforeUnmount(() => {
  window.removeEventListener('blur', releaseSingle)
  releaseSingle()
  clearTimeout(revealTimer)
  cancelControl()
  window.removeEventListener('storage', checkAccount)
  window.removeEventListener('keydown', onKey)
})
</script>

<style scoped>
.screen-wall {
  --line: rgba(175, 198, 230, .2);
  --muted: #afbdd2;
  --blue: #146dc7;
  display: flex; flex-direction: column; gap: 10px; min-height: 100%;
  height: 100%; color-scheme: dark; container-type: inline-size; color: #eff4ff; font-size: 13px;
}
.screen-wall:fullscreen { padding: 12px; background: var(--bg-primary); overflow: auto; }
.wall-tools { display: grid; gap: 8px; }
.wall-bar { min-width: 0; }
.screen-wall.immersive { position: fixed; inset: 0; z-index: 150; background: #070e19; padding: 6px; }
.immersive .wall-tools, .immersive footer {
  position: absolute; inset: 0 0 auto; z-index: 5; padding: 10px; background: #111b30f5;
  transition: opacity .18s; box-shadow: 0 2px 16px #0005;
}
.immersive footer { inset: auto 0 0; }
.immersive:not(.revealed) .wall-tools, .immersive:not(.revealed) footer {
  opacity: 0; pointer-events: none;
}
.immersive:not(.names) .tile-head { position: absolute; inset: 0 0 auto; z-index: 2; background: #142236ed; }
.immersive:not(.names) .wall-tile:not(:hover):not(:focus-within) .tile-head { opacity: 0; }
.immersive .stats label, .immersive .stats select { display: none; }
.wall-bar, .tile-head, label { display: flex; gap: 8px; align-items: center; }
.wall-bar { flex-wrap: wrap; color: var(--muted); }
.wall-bar strong, label, h3 { color: #eff4ff; }
.space, .summary, .device-name { flex: 1; min-width: 0; }
.summary, .device-name { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.summary { flex-basis: 140px; }
button, select, input:not([type="checkbox"]) {
  background: #25324b; color: #eff4ff; border: 1px solid var(--line);
  border-radius: 6px; min-height: 34px; padding: 6px 10px; max-width: 100%; font: inherit;
}
button, select, label, input[type="checkbox"] { cursor: pointer; }
input[type="checkbox"] { width: 16px; height: 16px; flex: none; accent-color: #358fed; }
select { padding-right: 7px; }
select.groups { width: 150px; }
input[type="range"] { padding: 0; width: 105px; accent-color: #449cf9; }
input[type="number"] { width: 85px; margin-left: auto; }
button { font-weight: 550; }
button:hover:not(:disabled) { background: #35476b; }
button.primary { background: var(--blue); border-color: #388be0; color: white; }
button.primary:hover:not(:disabled) { background: #207bd7; }
button:disabled { opacity: .5; cursor: default; }
button.danger, [role="alert"] { color: #ffadb4; }
:focus-visible { outline: 2px solid #84c9ff; outline-offset: -2px; }
.stats button, footer button { min-height: 29px; padding: 4px 8px; }
.symbol { display: grid; place-items: center; padding: 6px 8px; }
svg { width: 18px; height: 18px; stroke: currentColor; stroke-width: 1.75; fill: none; }
.wall-empty { flex: 1; display: grid; align-content: center; justify-items: center; gap: 14px;
  text-align: center; padding: 24px; border-radius: 10px; border: 1px solid var(--line); background: #1c2740; }
.wall-empty svg { width: 36px; height: 36px; color: var(--muted); }
p, small { color: var(--muted); overflow-wrap: anywhere; }
.wall-surface { overflow-y: auto; overflow-x: hidden; flex: 1 0 220px; min-height: 220px; scrollbar-width: thin; }
.wall-cells { display: grid; gap: 8px; position: relative; user-select: none; }
.wall-tile { min-width: 0; min-height: 0; position: relative; overflow: hidden; border-radius: 8px;
  border: 1px solid var(--line); display: flex; flex-direction: column;
  background: #202c44; container-type: inline-size; }
.wall-tile.highlight, .wall-tile.checked, .wall-tile.drop { border-color: #55acff; box-shadow: inset 0 0 0 1px #55acff; }
.tile-head { min-height: 36px; padding: 2px 6px 2px 10px; }
.pinned .device-name:before { content: '◆ '; font-size: 10px; color: #9fd1ff; }
.device-name[draggable="false"] { cursor: default; }
.thumb .take-control, .thumb .preview button { display: none; }
.thumb .tile-head { min-height: 28px; font-size: 12px; gap: 4px; }
.thumb .preview { cursor: pointer; }
.age { font-size: 12px; color: #c7d9ed; background: #1c2333e8; border-radius: 4px;
  padding: 4px; position: absolute; right: 5px; bottom: 5px; }
.age.problem { color: #ffd299; background: #372010ed; }
.refresh-cover { position: absolute; inset: 0; background: #0c121d; display: grid; place-content: center; gap: 8px; pointer-events: none; }
.refresh-cover button { pointer-events: auto; }
.display-select { max-width: 88px; font-size: 12px; min-height: 26px; padding: 2px 5px; }
.display-detail { flex: 1; min-width: 0; }
.metrics { padding: 10px; border-radius: 6px; background: #0f1828; display: grid; gap: 5px; }
.marquee { position: absolute; pointer-events: none; border: 1px solid #66baff; background: #479df233; z-index: 4; }
.splitter { z-index: 2; position: absolute; touch-action: none; border-radius: 5px; }
.splitter.column { width: 8px; top: 0; bottom: 0; cursor: col-resize; }
.splitter.row { height: 8px; left: 0; right: 0; cursor: row-resize; }
.splitter:hover, .splitter:focus-visible, .splitter:active { background: #459bdb88; }
.device-name { font-weight: 500; cursor: grab; }
.tile-head i { width: 7px; height: 7px; border-radius: 50%; background: var(--muted); }
[data-state="live"] i { background: #4bd4a3; }
[data-state="failed"] i, [data-state="timeout"] i, [data-state="auth"] i, [data-state="limited"] i,
[data-state="relayUnavailable"] i, [data-state="accountError"] i, [data-state="trustError"] i { background: #ff939b; }
[data-state="waiting"] i, [data-state="connecting"] i, [data-state="queued"] i { background: #edbb63; }
.more, .take-control { min-height: 28px; padding: 3px 7px; font-size: 12px; background: transparent; border: 0; }
.take-control { color: #92ceff; }
.preview { flex: 1; min-height: 0; background: #0c121d; position: relative; margin: 0 3px 3px;
  border-radius: 4px; display: flex; flex-direction: column; gap: 8px; align-items: center;
  justify-content: center; text-align: center; color: #c4cee0; cursor: zoom-in; }
.preview { container-type: size; }
.preview span, .idle-display, video { pointer-events: none; }
.idle-display { width: 31px; height: 31px; color: #8a99ae; }
[data-state="offline"] .idle-display { color: #e1ad62; }
[data-state="offline"] i { background: #e1ad62; }
.thumb .idle-display { display: none; }
@container (max-height: 153px) or (max-width: 163px) {
  .idle-display { display: none; }
}
.preview video.operating { pointer-events: auto; outline: 3px solid #fbb34b; outline-offset: -3px; cursor: default; }
.preview button { min-height: 28px; }
.focused .main .preview { cursor: zoom-out; }
video { position: absolute; width: 100%; height: 100%; object-fit: contain; inset: 0; }
.vacant { position: relative; flex: 1; border: none; background: #1a2338; color: #667690; font-size: 24px; }
.vacant small { position: absolute; top: 10px; left: 12px; font-size: 12px; opacity: .6; }
.vacant:hover { color: white; }
dialog { margin: auto; width: min(430px, 94vw); border-radius: 12px; background: #1d2942;
  color: #f5f7ff; border: 1px solid var(--line); box-shadow: 0 16px 50px #0005; }
dialog::backdrop { background: #060a15af; }
form { display: flex; flex-direction: column; gap: 12px; padding: 20px; max-height: 86dvh; overflow: auto; }
.wall-picker { display: grid; overflow: auto; min-height: 76px; max-height: 45dvh; align-content: start; gap: 3px; }
.wall-picker label, .wall-picker button { overflow-wrap: anywhere; padding: 10px; border-radius: 6px; text-align: left; }
.wall-picker label:hover { background: #263653; }
.wall-picker label span { flex: 1; }
.wall-picker small { display: block; }
@container (max-width: 1030px) {
  input.density { display: none; }
}
@container (max-width: 650px) {
  .wall-bar { gap: 6px; }
  .wall-bar .space { display: none; }
  .wall-bar .summary { flex: 1 1 100px; white-space: normal; overflow-wrap: anywhere; }
  select.groups { flex: 1; min-width: 106px; }
  .dock { display: none; }
  .wall-tools { gap: 6px; }
}
@container (max-width: 425px) {
  .tile-head { min-height: 40px; }
  .wall-bar > button, .wall-bar > select { padding: 5px 7px; }
  .wall-bar .summary { font-size: 12px; }
  button { min-height: 36px; }
}
@container (max-width: 255px) {
  .take-control { display: none; }
}
@container (max-width: 340px) {
  .display-select { display: none; }
}
@container (max-width: 180px) {
  .tile-head { gap: 3px; padding: 2px 4px; }
}
</style>
