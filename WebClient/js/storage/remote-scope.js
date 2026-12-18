// Only the server and account identity travel with the handoff. The remote
// window shares localStorage with the launcher, even after a different login.
export function remoteScope(server) {
    try {
        const current = localStorage.getItem('quickdesk_signaling_url') || 'wss://qdsignaling.quickcoder.cc';
        if (server !== current) return null;
        const url = new URL(server);
        const loopback = ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname);
        if (url.username || url.password || url.search || url.hash ||
            (url.protocol !== 'wss:' && !(loopback && url.protocol === 'ws:'))) return null;
        const id = JSON.parse(localStorage.getItem('quickdesk_user_info'))?.id;
        if (!!id !== !!localStorage.getItem('quickdesk_user_access_token')) return null;
        return JSON.stringify([server, id || null]);
    } catch {
        return null;
    }
}
