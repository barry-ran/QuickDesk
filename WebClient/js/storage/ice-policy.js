// Shared by the Vue shell and the standalone remote page. Read it once per
// new cloud connection so changing the setting does not disrupt live peers.
const storageKey = 'quickdesk_ice_transport_policy';

export function readIceTransportPolicy(store = localStorage) {
    return store.getItem(storageKey) === 'relay' ? 'relay' : 'all';
}

export function saveIceTransportPolicy(policy, store = localStorage) {
    store.setItem(storageKey, policy === 'relay' ? 'relay' : 'all');
}
