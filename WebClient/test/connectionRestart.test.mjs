import test from 'node:test';
import assert from 'node:assert/strict';
import { DataChannelHandler } from '../js/protocol/datachannel-handler.js';

class ControlChannel {
    constructor() {
        this.label = 'control';
        this.readyState = 'connecting';
        this.sent = [];
    }
    open() { this.readyState = 'open'; this.onopen?.(); }
    close() { this.readyState = 'closed'; this.onclose?.(); }
    send(data) {
        if (this.readyState !== 'open') throw new Error('channel closed');
        this.sent.push([...new Uint8Array(data)]);
    }
}

function fixture(t) {
    const handler = new DataChannelHandler();
    const channel = new ControlChannel();
    handler.handleDataChannel(channel);
    t.after(() => handler.destroy());
    return { handler, channel };
}

test('restart requests require the control-open event and an open channel', t => {
    const { handler, channel } = fixture(t);
    assert.equal(handler.requestIceRestart(), false);
    assert.equal(handler.requestSdpRestart(), false);
    channel.readyState = 'open';
    assert.equal(handler.requestIceRestart(), false, 'readyState alone does not establish control readiness');
    assert.deepEqual(channel.sent, []);
    channel.open();
    assert.equal(handler.requestIceRestart(), true);
    channel.readyState = 'closing';
    assert.equal(handler.requestSdpRestart(), false);
    assert.equal(channel.sent.length, 1);
});

test('ICE and SDP requests send their exact protocol flag without quality settings', t => {
    const { handler, channel } = fixture(t);
    channel.open();
    assert.equal(handler.requestIceRestart(), true);
    assert.equal(handler.requestSdpRestart(), true);
    assert.deepEqual(channel.sent, [[114, 2, 24, 1], [114, 2, 32, 1]]);
});

test('a close during send is reported as unsent rather than throwing', t => {
    const { handler, channel } = fixture(t);
    channel.open();
    channel.send = () => {
        channel.close();
        throw new Error('transport closed before sending');
    };
    assert.equal(handler.requestIceRestart(), false);
    assert.equal(handler.requestSdpRestart(), false);
    assert.deepEqual(channel.sent, []);
});

test('closed and destroyed sessions cannot queue restart requests for another session', t => {
    const { handler, channel } = fixture(t);
    channel.open();
    channel.close();
    assert.equal(handler.requestIceRestart(), false);
    handler.destroy();
    assert.equal(handler.requestSdpRestart(), false);
    assert.deepEqual(channel.sent, []);
});

test('existing minimum-bitrate requests preserve their wire representation', t => {
    const { handler, channel } = fixture(t);
    channel.open();
    assert.equal(handler.sendPeerConnectionParameters({ preferredMinBitrateBps: 0 }), true);
    assert.deepEqual(channel.sent, [[114, 2, 8, 0]]);
});

test('a replaced control channel ignores old readiness callbacks', t => {
    const { handler, channel: oldChannel } = fixture(t);
    oldChannel.open();
    const currentChannel = new ControlChannel();
    handler.handleDataChannel(currentChannel);
    oldChannel.onopen();
    assert.equal(handler.requestIceRestart(), false);
    currentChannel.open();
    oldChannel.close();
    assert.equal(handler.requestIceRestart(), true);
    assert.deepEqual(currentChannel.sent, [[114, 2, 24, 1]]);
    assert.deepEqual(oldChannel.sent, []);
});

test('a received control channel that is already open supports requests immediately', t => {
    const handler = new DataChannelHandler();
    t.after(() => handler.destroy());
    const channel = new ControlChannel();
    channel.readyState = 'open';
    let readyEvents = 0;
    handler.addEventListener('controlReady', () => ++readyEvents);
    handler.handleDataChannel(channel);
    assert.equal(readyEvents, 1);
    assert.equal(handler.requestSdpRestart(), true);
    assert.deepEqual(channel.sent, [[114, 2, 32, 1]]);
});
