"""Local, opaque PeerTransport relay. All routing state belongs to one event loop.

The runner controls proximity through this Python API; apps cannot control it.
No profile, post, signature or sync-message decoding belongs here.
"""
from __future__ import annotations

import asyncio
import base64
import concurrent.futures
from dataclasses import dataclass, field
import json
import secrets
import struct
import threading
import uuid

MAX_FRAME = 1_048_576
MAX_BUFFER = 8 * MAX_FRAME


@dataclass(eq=False)
class Peer:
    endpoint: str
    context: str
    writer: asyncio.StreamWriter


@dataclass
class Link:
    initiator: str
    recipient: str
    id: str = field(default_factory=lambda: str(uuid.uuid4()))
    phase: str = "requested"
    verified: set[str] = field(default_factory=set)


class PeerRelay:
    def __init__(self):
        self.token = secrets.token_urlsafe(32)
        self.port = None
        self._loop = None
        self._thread = None
        self._peers: dict[str, Peer] = {}
        self._visible: set[frozenset[str]] = set()
        self._links: dict[frozenset[str], Link] = {}
        self._next_request: dict[frozenset[str], str] = {}
        self._requests: list[tuple[str, str]] = []
        self._held: dict[frozenset[str], list[tuple[str, dict]]] = {}
        self._captures: dict[frozenset[str], list[tuple[str, str]]] = {}
        self._writers: set[asyncio.StreamWriter] = set()
        self._tasks: set[asyncio.Task] = set()

    def __enter__(self):
        ready = concurrent.futures.Future()

        def run():
            loop = asyncio.new_event_loop()
            self._loop = loop
            asyncio.set_event_loop(loop)
            try:
                server = loop.run_until_complete(asyncio.start_server(self._client, "127.0.0.1", 0))
                self._server = server
                self.port = server.sockets[0].getsockname()[1]
                ready.set_result(None)
                loop.run_forever()
            except BaseException as error:
                if not ready.done():
                    ready.set_exception(error)
                else:
                    raise
            finally:
                loop.close()

        self._thread = threading.Thread(target=run, name="peer-relay", daemon=True)
        self._thread.start()
        ready.result(timeout=10)
        return self

    def __exit__(self, *_):
        try:
            self._call(self._shutdown())
        finally:
            self._loop.call_soon_threadsafe(self._loop.stop)
            self._thread.join(timeout=10)

    def _call(self, coroutine):
        future = asyncio.run_coroutine_threadsafe(coroutine, self._loop)
        try:
            return future.result(timeout=10)
        except concurrent.futures.TimeoutError:
            future.cancel()
            raise

    def environment(self, endpoint: str, host: str = "127.0.0.1") -> dict[str, str]:
        return {"PEERS_TEST_RELAY_HOST": host, "PEERS_TEST_RELAY_PORT": str(self.port),
                "PEERS_TEST_RELAY_TOKEN": self.token, "PEERS_TEST_ENDPOINT": endpoint}

    def set_nearby(self, first: str, second: str, nearby: bool = True):
        """Change simulated proximity, independently of app connection approval."""
        if first == second:
            raise ValueError("A peer cannot discover itself")
        return self._call(self._set_nearby(first, second, nearby))

    def rediscover(self, observer: str, other: str, *, fault: str | None = None):
        """Restore reachability but send a single, one-way discovery callback."""
        async def change():
            pair = frozenset((observer, other))
            assert pair not in self._visible and fault in (None, "fail", "stall", "reject")
            self._visible.add(pair)
            if fault:
                self._next_request[pair] = fault
            self._emit(observer, type="found", endpoint=other, context=self._peers[other].context)
        self._call(change())

    def requests(self):
        async def snapshot():
            return list(self._requests)
        return self._call(snapshot())

    def capture_payloads(self, first: str, second: str):
        """Start recording opaque payloads for a single link."""
        async def start():
            self._captures[frozenset((first, second))] = []
        self._call(start())

    def collected_payloads(self, first: str, second: str):
        async def finish():
            return self._captures.pop(frozenset((first, second)))
        return self._call(finish())

    def hold_payloads(self, first: str, second: str, hold: bool = True):
        """Pause opaque payload delivery without disconnecting either app."""
        async def update():
            pair = frozenset((first, second))
            if hold:
                self._held.setdefault(pair, [])
            else:
                for target, frame in self._held.pop(pair, []):
                    self._emit(target, **frame)
        return self._call(update())

    def step_payloads(self, first: str, second: str):
        """Forward currently held packets while leaving subsequent responses paused."""
        async def step():
            queue = self._held[frozenset((first, second))]
            packets = [(frame["endpoint"], frame["data"]) for _, frame in queue]
            for target, frame in queue:
                self._emit(target, **frame)
            queue.clear()
            return packets
        return self._call(step())

    def registered(self) -> set[str]:
        async def snapshot():
            return set(self._peers)
        return self._call(snapshot())

    async def _set_nearby(self, first, second, nearby):
        pair = frozenset((first, second))
        if nearby == (pair in self._visible):
            return
        if nearby:
            self._visible.add(pair)
            if first in self._peers and second in self._peers:
                self._found(self._peers[first], self._peers[second])
        else:
            self._visible.discard(pair)
            # Emit loss before disconnect to prevent automatic reconnect to an absent peer.
            for endpoint, other in ((first, second), (second, first)):
                self._emit(endpoint, type="lost", endpoint=other)
            self._end(pair, "disconnected")

    def _found(self, first, second):
        self._emit(first.endpoint, type="found", endpoint=second.endpoint, context=second.context)
        self._emit(second.endpoint, type="found", endpoint=first.endpoint, context=first.context)

    def _emit(self, target, **frame):
        if peer := self._peers.get(target):
            self._write(peer.writer, frame)

    @staticmethod
    def _write(writer, frame):
        if writer.is_closing():
            return
        body = json.dumps(frame, separators=(",", ":")).encode()
        if len(body) > MAX_FRAME or writer.transport.get_write_buffer_size() + len(body) + 4 > MAX_BUFFER:
            writer.close()
            return
        writer.write(struct.pack("!I", len(body)) + body)

    @staticmethod
    async def _read(reader):
        first = await reader.readexactly(1)
        header = first + await asyncio.wait_for(reader.readexactly(3), timeout=10)
        size, = struct.unpack("!I", header)
        if not 0 < size <= MAX_FRAME:
            raise ValueError("Invalid frame length")
        # A started frame must finish; idle registered connections may remain open.
        body = await asyncio.wait_for(reader.readexactly(size), timeout=10)
        frame = json.loads(body)
        if not isinstance(frame, dict) or not isinstance(frame.get("type"), str):
            raise ValueError("Invalid frame")
        return frame

    @staticmethod
    def _string(frame, key):
        value = frame.get(key)
        if not isinstance(value, str) or not value or len(value) > 256:
            raise ValueError(f"Invalid {key}")
        return value

    @staticmethod
    def _bytes(frame, key):
        value = frame.get(key)
        if not isinstance(value, str):
            raise ValueError(f"Missing {key}")
        base64.b64decode(value, validate=True)
        return value

    async def _client(self, reader, writer):
        task = asyncio.current_task()
        self._tasks.add(task)
        self._writers.add(writer)
        peer = None
        try:
            if len(self._writers) > 32:
                raise ValueError("Too many relay clients")
            frame = await asyncio.wait_for(self._read(reader), timeout=10)
            token = frame.get("token")
            if (frame["type"] != "register" or type(frame.get("version")) is not int or frame["version"] != 1
                    or not isinstance(token, str) or not secrets.compare_digest(token, self.token)):
                raise ValueError("Invalid registration")
            endpoint = self._string(frame, "endpoint")
            if endpoint in self._peers:
                raise ValueError("Endpoint already registered")
            peer = Peer(endpoint, self._bytes(frame, "context"), writer)
            self._peers[endpoint] = peer
            self._emit(endpoint, type="registered", version=1)
            for other in list(self._peers.values()):
                if frozenset((endpoint, other.endpoint)) in self._visible:
                    self._found(peer, other)
            while True:
                frame = await self._read(reader)
                self._dispatch(peer, frame)
                await asyncio.wait_for(writer.drain(), timeout=10)
        except (ValueError, KeyError, TypeError, UnicodeError) as error:
            self._write(writer, {"type": "error", "message": str(error)})
        except (asyncio.IncompleteReadError, ConnectionError, TimeoutError):
            pass
        finally:
            if peer is not None:
                self._peers.pop(peer.endpoint, None)
                for other in list(self._peers):
                    pair = frozenset((peer.endpoint, other))
                    if pair in self._visible:
                        self._emit(other, type="lost", endpoint=peer.endpoint)
                    self._end(pair, "disconnected")
            writer.close()
            try:
                await writer.wait_closed()
            except ConnectionError:
                pass
            self._writers.discard(writer)
            self._tasks.discard(task)

    def _dispatch(self, peer, frame):
        kind = frame["type"]
        if kind not in {"request", "accept", "verify", "payload", "disconnect"}:
            raise ValueError("Unknown command")
        endpoint = self._string(frame, "endpoint")
        pair = frozenset((peer.endpoint, endpoint))
        submission = kind in {"request", "payload"}
        request_id = self._string(frame, "id") if submission else None

        def ack(message=None):
            response = {"type": "ack", "id": request_id}
            if message:
                response["message"] = message
            self._emit(peer.endpoint, **response)

        if kind == "request":
            context = self._bytes(frame, "context")
            self._requests.append((peer.endpoint, endpoint))
            fault = self._next_request.pop(pair, None)
            if fault == "fail":
                ack("Transient connection failure")
                return
            if endpoint == peer.endpoint or endpoint not in self._peers or pair not in self._visible:
                ack("Peer is not discoverable")
                return
            if pair in self._links:
                ack("Connection already pending or connected")
                return
            link = Link(peer.endpoint, endpoint)
            self._links[pair] = link
            ack()
            self._emit(peer.endpoint, type="connecting", endpoint=endpoint, link=link.id)
            if fault == "stall":
                return
            if fault == "reject":
                self._end(pair, "rejected")
                return
            self._emit(endpoint, type="incoming", endpoint=peer.endpoint, link=link.id, context=context)
            return

        link = self._links.get(pair)
        if link is None or frame.get("link") != link.id:
            if submission:
                ack("Connection no longer exists")
            return  # Late approval/disconnect from a previous connection is harmless.
        if kind == "disconnect":
            self._end(pair, "disconnected")
        elif kind == "accept":
            if peer.endpoint != link.recipient or link.phase != "requested":
                raise ValueError("Unexpected acceptance")
            if not isinstance(frame.get("accepted"), bool):
                raise ValueError("Invalid acceptance")
            if not frame["accepted"]:
                self._end(pair, "rejected")
                return
            link.phase = "verifying"
            for target, other in ((link.initiator, link.recipient), (link.recipient, link.initiator)):
                self._emit(target, type="verify", endpoint=other, link=link.id)
        elif kind == "verify":
            if link.phase != "verifying" or peer.endpoint in link.verified:
                raise ValueError("Unexpected verification")
            if not isinstance(frame.get("accepted"), bool):
                raise ValueError("Invalid verification")
            if not frame["accepted"]:
                self._end(pair, "rejected")
                return
            link.verified.add(peer.endpoint)
            if len(link.verified) == 2:
                link.phase = "connected"
                for target, other in ((link.initiator, link.recipient), (link.recipient, link.initiator)):
                    self._emit(target, type="connected", endpoint=other, link=link.id)
        elif kind == "payload":
            data = self._bytes(frame, "data")
            if link.phase != "connected":
                ack("Peer is not connected")
                return
            # Ack is relay submission only. No receiver/application acknowledgement.
            ack()
            if pair in self._captures:
                self._captures[pair].append((peer.endpoint, data))
            payload = dict(type="payload", endpoint=peer.endpoint, link=link.id, data=data)
            if pair in self._held:
                queue = self._held[pair]
                if sum(len(item[1]["data"]) for item in queue) + len(data) > MAX_BUFFER:
                    self._end(pair, "disconnected")
                    return
                queue.append((endpoint, payload))
            else:
                self._emit(endpoint, **payload)

    def _end(self, pair, state):
        self._held.pop(pair, None)
        link = self._links.pop(pair, None)
        if link:
            self._emit(link.initiator, type=state, endpoint=link.recipient, link=link.id)
            self._emit(link.recipient, type=state, endpoint=link.initiator, link=link.id)

    async def _shutdown(self):
        self._server.close()
        await self._server.wait_closed()
        for writer in list(self._writers):
            writer.close()
        tasks = list(self._tasks)
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
