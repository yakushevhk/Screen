#!/usr/bin/env python3
"""Small stdio MCP client used by Open Studio Native smoke tests."""
import json
import os
import select
import subprocess
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXE = os.path.join(ROOT, "OpenStudioNative.app", "Contents", "MacOS", "OpenStudioNative")


def frame(message):
    body = json.dumps(message).encode()
    return b"Content-Length: " + str(len(body)).encode() + b"\r\n\r\n" + body


def parse_messages(buffer):
    messages = []
    position = 0
    while True:
        end = buffer.find(b"\r\n\r\n", position)
        if end < 0:
            break
        header = buffer[position:end].decode(errors="ignore")
        length = int(header.split("Content-Length:")[1].splitlines()[0].strip())
        if len(buffer) < end + 4 + length:
            break
        messages.append(json.loads(buffer[end + 4:end + 4 + length]))
        position = end + 4 + length
    return messages, buffer[position:]


class MCPClient:
    def __init__(self, executable=EXE):
        self.process = subprocess.Popen(
            [executable, "--mcp"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
        self.buffer = b""
        self.next_id = 0
        self.rpc("initialize", {})
        self.process.stdin.write(frame({"jsonrpc": "2.0", "method": "notifications/initialized"}))
        self.process.stdin.flush()

    def rpc(self, method, params=None, timeout=30):
        self.next_id += 1
        message_id = self.next_id
        message = {"jsonrpc": "2.0", "id": message_id, "method": method}
        if params is not None:
            message["params"] = params
        self.process.stdin.write(frame(message))
        self.process.stdin.flush()
        deadline = time.time() + timeout
        while time.time() < deadline:
            readable, _, _ = select.select([self.process.stdout], [], [], 0.2)
            if readable:
                self.buffer += os.read(self.process.stdout.fileno(), 65536)
                messages, self.buffer = parse_messages(self.buffer)
                for message in messages:
                    if message.get("id") == message_id:
                        return message
        raise TimeoutError(method)

    def tool(self, name, arguments=None, timeout=30):
        response = self.rpc("tools/call", {"name": name, "arguments": arguments or {}}, timeout)
        if "error" in response:
            raise RuntimeError(f"{name}: {response['error'].get('message')}")
        content = response.get("result", {}).get("content", [])
        return content[0].get("text", "") if content else ""

    def close(self, kill=False):
        if kill:
            self.process.kill()
        else:
            try:
                self.process.stdin.close()
            except Exception:
                pass
            self.process.terminate()
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
