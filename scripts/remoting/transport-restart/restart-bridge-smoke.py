#!/usr/bin/env python3
"""Check a built native bridge without loading credentials or opening sessions."""
import argparse
import json
from pathlib import Path
from queue import Empty, Full, Queue
import struct
import subprocess
import sys
import tempfile
import threading
import time


class NativeChannel:
    def __init__(self, executable, stderr):
        self.process = subprocess.Popen(
            [str(executable)], cwd=str(executable.parent), stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=stderr, bufsize=0,
        )
        self.buffer = bytearray()
        self.output = Queue(maxsize=16)
        self.reader_stop = threading.Event()
        self.reader = threading.Thread(target=self.read_stdout, daemon=True)
        self.reader.start()

    def read_stdout(self):
        try:
            while not self.reader_stop.is_set():
                data = self.process.stdout.read(65536)
                if not self.queue_output(data) or not data:
                    return
        except (OSError, ValueError):
            self.queue_output(None)

    def queue_output(self, data):
        while not self.reader_stop.is_set():
            try:
                self.output.put(data, timeout=0.1)
                return True
            except Full:
                continue
        return False

    def send(self, message):
        data = json.dumps(message, separators=(",", ":")).encode()
        self.process.stdin.write(struct.pack("<I", len(data)) + data)
        self.process.stdin.flush()

    def until(self, predicate, timeout=10):
        deadline = time.monotonic() + timeout
        while True:
            if len(self.buffer) >= 4:
                size = struct.unpack("<I", self.buffer[:4])[0]
                if size > 8 * 1024 * 1024:
                    raise RuntimeError("Native frame exceeded expected size")
                if len(self.buffer) >= size + 4:
                    value = json.loads(self.buffer[4:size + 4])
                    del self.buffer[:size + 4]
                    if predicate(value):
                        return value
                    continue
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("Timed out waiting for expected native response")
            try:
                data = self.output.get(timeout=remaining)
            except Empty:
                raise TimeoutError("Timed out waiting for native output") from None
            if data is None:
                raise RuntimeError("Native output reader failed")
            if not data:
                raise RuntimeError("Native process exited before expected response")
            self.buffer.extend(data)

    def close(self):
        if self.process.stdin and not self.process.stdin.closed:
            self.process.stdin.close()
        return self.process.wait(timeout=7)

    def cleanup(self):
        self.reader_stop.set()
        try:
            if self.process.poll() is None:
                self.process.kill()
                self.process.wait(timeout=5)
        finally:
            self.reader.join(timeout=5)
            self.process.stdout.close()
            if self.process.stdin and not self.process.stdin.closed:
                self.process.stdin.close()


def require(condition):
    if not condition:
        raise RuntimeError("Native bridge response did not match its contract")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--client", required=True, type=Path)
    args = parser.parse_args()
    executable = args.client.resolve(strict=True)
    with tempfile.TemporaryFile() as stderr:
        channel = NativeChannel(executable, stderr)
        try:
            channel.send({"type": "hello", "protocol_version": 3})
            hello = channel.until(lambda message: message.get("type") == "helloResponse")
            if not (hello.get("requestIceRestartSupported") is True and
                    hello.get("requestSdpRestartSupported") is True):
                channel.close()
                print(json.dumps({"status": "unavailable", "reason": "core_does_not_advertise_restart_bridge"}))
                return 2
            for index, kind in enumerate(("Ice", "Sdp"), start=1):
                request_id = f"bridge-smoke-{index}"
                connection_id = "bridge-smoke-no-session"
                channel.send({"type": f"request{kind}Restart", "connectionId": connection_id,
                              "requestId": request_id})
                response = channel.until(lambda message: message.get("type") == "transportRestartResponse"
                                         and message.get("requestId") == request_id)
                require(response.get("connectionId") == connection_id)
                require(response.get("restartType") == kind.lower())
                require(response.get("accepted") is False)
                require(response.get("hostAcknowledged") is False)
                require(response.get("transportReady") is False)
                require(response.get("status") == "rejected")
                require(response.get("errorCode") == "NOT_CONNECTED")
            channel.send({"type": "requestIceRestart", "connectionId": "bridge-smoke-no-session"})
            invalid = channel.until(lambda message: message.get("type") == "transportRestartResponse"
                                    and message.get("requestId") == "")
            require(invalid.get("connectionId") == "bridge-smoke-no-session")
            require(invalid.get("restartType") == "ice")
            require(invalid.get("accepted") is False)
            require(invalid.get("hostAcknowledged") is False)
            require(invalid.get("transportReady") is False)
            require(invalid.get("status") == "rejected")
            require(invalid.get("errorCode") == "INVALID_ARGUMENT")
            channel.send({"type": "disconnectAll"})
            channel.until(lambda message: message.get("type") == "disconnectAllResponse")
            exit_code = channel.close()
            require(exit_code == 0)
            print(json.dumps({"status": "bridge_smoke_passed", "correlation_and_rejection": "passed",
                              "idle_eof_exit": exit_code, "connected_restart": "not_exercised",
                              "host_acknowledgement": "not_available"}))
            return 0
        finally:
            channel.cleanup()


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as error:
        # Never dump native output or exception details that could contain credentials.
        print(json.dumps({"status": "failed", "error_type": type(error).__name__}), file=sys.stderr)
        sys.exit(1)
