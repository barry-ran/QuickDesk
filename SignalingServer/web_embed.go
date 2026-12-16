package signaling

import "embed"

// Vite emits shared chunks named _plugin-*.js. Directory traversal by
// embed skips underscore-prefixed names, so explicitly match asset files.
//
//go:embed web/dist/* web/dist/assets/*
var WebDistFS embed.FS
