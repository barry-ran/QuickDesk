import { ref, onBeforeUnmount } from 'vue'

export function useCompact(max = 740) {
  const query = window.matchMedia('(max-width: '+max+'px)')
  const compact = ref(query.matches)
  function update() { compact.value = query.matches }
  query.addEventListener('change', update)
  onBeforeUnmount(()=>query.removeEventListener('change', update))
  return compact
}
