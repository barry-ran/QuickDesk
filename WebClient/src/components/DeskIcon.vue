<template>
  <svg :width="size" :height="size" viewBox="0 0 24 24" fill="none" stroke="currentColor"
       stroke-linecap="round" stroke-linejoin="round" stroke-width="1.7" aria-hidden="true" focusable="false">
    <path :d="paths[name]"/>
  </svg>
</template>

<script setup>
defineProps({ name:{ type:String, required:true }, size:{ type:Number, default:18 } })
const paths = {
  monitor:'M4 4h16a1.5 1.5 0 0 1 1.5 1.5v10A1.5 1.5 0 0 1 20 17H4a1.5 1.5 0 0 1-1.5-1.5v-10A1.5 1.5 0 0 1 4 4ZM12 17v3m-4 0h8',
  devices:'M11 16H4a1.5 1.5 0 0 1-1.5-1.5V5.5A1.5 1.5 0 0 1 4 4h13a1.5 1.5 0 0 1 1.5 1.5V7M6 20h5m-2-4v4m6.5-10H20a1.5 1.5 0 0 1 1.5 1.5v8A1.5 1.5 0 0 1 20 21h-4.5a1.5 1.5 0 0 1-1.5-1.5v-8A1.5 1.5 0 0 1 15.5 10Zm2 8.3h.5',
  grid:'M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z',
  record:'M4 5h16a1.5 1.5 0 0 1 1.5 1.5v11A1.5 1.5 0 0 1 20 19H4a1.5 1.5 0 0 1-1.5-1.5v-11A1.5 1.5 0 0 1 4 5ZM10 9l5 3-5 3z',
  user:'M16 8a4 4 0 1 1-8 0 4 4 0 0 1 8 0ZM4.5 20c.5-4 3.5-5.5 7.5-5.5s7 1.5 7.5 5.5',
  settings:'M4 6h9m4 0h3M4 12h3m4 0h9M4 18h9m4 0h3M17 6a2 2 0 1 1-4 0 2 2 0 0 1 4 0ZM11 12a2 2 0 1 1-4 0 2 2 0 0 1 4 0ZM17 18a2 2 0 1 1-4 0 2 2 0 0 1 4 0Z',
  info:'M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0ZM12 11v5m0-8h.01',
  logout:'M10 4H5a1 1 0 0 0-1 1v14a1 1 0 0 0 1 1h5m-1-8h12m-4-4 4 4-4 4',
  history:'M3 5v5h5M3 10a9 9 0 1 1 1.5 7M12 7.5V12l3 2',
  open:'M5 19 19 5M7 5h12v12',
  arrow:'M4 12h16m-6-6 6 6-6 6',
  delete:'M4 6h16M9 6V3h6v3M6 6l1 14a1 1 0 0 0 1 1h8a1 1 0 0 0 1-1l1-14m-8 4v7m4-7v7',
  star:'M12 2.8l2.8 5.8 6.4.9-4.6 4.5 1.1 6.4L12 17.3l-5.7 3.1L7.4 14 2.8 9.5l6.4-.9z',
  link:'M9 15l6-6M7.5 10.5l-2 2a4.3 4.3 0 1 0 6 6l2-2M10.5 7.5l2-2a4.3 4.3 0 1 1 6 6l-2 2',
  down:'M6 9l6 6 6-6',
}
</script>
