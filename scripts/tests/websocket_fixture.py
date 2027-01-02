"""Loopback-only peers for the production WebSocket provisioning regression."""
import base64
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import socket
import struct
import threading
import time


class ProvisioningServer(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self):
        super().__init__(("127.0.0.1", 0), Handler)
        self.lock = threading.Lock()
        self.requests = {}
        self.connections = set()
        self.thread = threading.Thread(target=self.serve_forever, daemon=True)

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *_):
        self.shutdown()
        with self.lock:
            sockets = list(self.connections)
        for connection in sockets:
            try:
                connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            connection.close()
        self.server_close()
        self.thread.join(timeout=5)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def register(self):
        name = self.path.strip("/").split("/")[0]
        with self.server.lock:
            key = (self.command, name)
            self.server.requests[key] = self.server.requests.get(key, 0) + 1
            count = self.server.requests[key]
            self.server.connections.add(self.connection)
        return name, count

    def do_GET(self):
        mode, count = self.register()
        try:
            self.websocket(mode, count)
        except (OSError, EOFError):
            pass
        finally:
            with self.server.lock:
                self.server.connections.discard(self.connection)
            self.close_connection = True

    def do_POST(self):
        self.register()
        try:
            self.rfile.read(int(self.headers.get("Content-Length", "0")))
            self.rfile.read(1)
        except OSError:
            pass
        finally:
            with self.server.lock:
                self.server.connections.discard(self.connection)
            self.close_connection = True

    def websocket(self, mode, count):
        nonce = self.headers.get("Sec-WebSocket-Key")
        if not nonce:
            self.send_error(400)
            return
        accept = base64.b64encode(hashlib.sha1((nonce + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        self.send_response(101, "Switching Protocols")
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", accept)
        self.end_headers()
        if mode == "silent" or mode == "retry" and count == 1:
            self.ignore_until_disconnect()
            return
        if mode == "repeat":
            while True:
                self.send({"result": "GiveIdentifier"})
                self.receive()
        if mode == "late":
            time.sleep(0.6)
        self.send({"result": "GiveIdentifier"})
        self.receive()
        self.send({"result": "GiveStartProvisioningData"})
        self.receive()
        self.send({"result": "GiveEndProvisioningData", "cpim": "Bwg="})
        self.receive()
        if mode == "end-silent":
            self.ignore_until_disconnect()
            return
        self.send({"result": "ProvisioningSuccess", "adi_pb": "CQ=="})
        self.receive()

    def ignore_until_disconnect(self):
        # No provisioning response, ping reply, or close acknowledgement.
        while self.rfile.read(1024):
            pass

    def send(self, value):
        payload = json.dumps(value).encode()
        if len(payload) >= 126:
            raise ValueError("The fixture uses only short frames")
        self.wfile.write(bytes([0x81, len(payload)]) + payload)
        self.wfile.flush()

    def receive(self):
        header = self.rfile.read(2)
        if len(header) != 2:
            raise EOFError
        opcode, length = header[0] & 15, header[1] & 127
        if length == 126:
            length = struct.unpack("!H", self.rfile.read(2))[0]
        elif length == 127:
            length = struct.unpack("!Q", self.rfile.read(8))[0]
        mask = self.rfile.read(4) if header[1] & 128 else b""
        data = self.rfile.read(length)
        if mask:
            data = bytes(value ^ mask[index % 4] for index, value in enumerate(data))
        if opcode == 8:
            self.wfile.write(bytes([0x88, len(data)]) + data)
            self.wfile.flush()
            raise EOFError
        return data