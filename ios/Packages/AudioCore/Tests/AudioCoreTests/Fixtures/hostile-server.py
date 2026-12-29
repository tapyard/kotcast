"""Serves one file over HTTP/1.1 on loopback and spoils the traffic on command. For HostileServerTests.

    python3 -I hostile-server.py FILE BYTES_PER_SECOND TRICKLE_BYTES_PER_SECOND

The speed is that of the whole line, shared by all connections. Prints "port N", then reads one command per line from stdin
and ends when that closes:

    ok       all is well again
    mute     requests are accepted and never answered
    headers  the headers of an answer, then nothing
    body     a part of the body, then nothing, the connection open
    reset    every connection is reset, and so is each new one once it has asked
    trickle  a few hundred bytes a second
    crawl    the answers under way now drop to that speed for good, on a line of their own; new ones are as fast as ever
    report   prints one line of JSON about the requests seen

And, on top of any of these, what the network itself does (as the DPI of a provider does it, not the server):

    network-silences  a connection passes 16 KB, counted over its whole life, then goes silent with no reset, while new
                      connections pass at the same moment; one that has passed more already goes silent at once
    network-passes    no more of that; connections that were silenced stay dead

A response that is under way when mute, headers or body begins stays dead for good, as a connection does whose packets
were lost for long. A trickle only makes it slow. What happens is logged to stderr.
"""

import asyncio
import json
import socket
import struct
import sys
import time

FREEZES = ("mute", "headers", "body")
# Sent by a new answer in "body" mode: half a second of the tone, so that asking again does not keep the sound alive.
BEFORE_THE_FREEZE = 2000
# What a connection passes while the network silences.
PASSES = 16384


class Server:
    def __init__(self, data, speed, trickle):
        self.data = data
        self.speed = speed
        self.trickle = trickle
        self.silences = False
        self.silenced = 0  # connections the network silenced
        self.mode = "ok"
        self.freezes = 0  # how often a freeze has begun
        self.crawls = 0  # how often the answers under way were slowed for good
        self.line_free = 0.0
        self.writers = set()
        self.connections = 0
        self.met = {}  # mode -> requests that arrived in it and answers that were under way when it began
        self.answering = 0
        self.small = 0
        self.agents = set()

    def log(self, text):
        print("%.3f %s" % (time.monotonic(), text), file=sys.stderr, flush=True)

    def set(self, mode):
        self.log(mode)
        if mode in ("network-silences", "network-passes"):
            self.silences = mode == "network-silences"
            return
        if mode == "crawl":
            self.crawls += 1
            self.met[mode] = self.met.get(mode, 0) + self.answering
            return
        self.mode = mode
        self.met[mode] = self.met.get(mode, 0) + self.answering
        self.line_free = 0.0
        if mode in FREEZES:
            self.freezes += 1
        if mode == "reset":
            for writer in list(self.writers):
                reset(writer)

    async def pace(self, count):
        """Waits until the line has carried `count` bytes."""
        rate = self.trickle if self.mode == "trickle" else self.speed
        now = asyncio.get_running_loop().time()
        self.line_free = max(now, self.line_free) + count / rate
        await asyncio.sleep(self.line_free - now)

    async def serve(self, reader, writer):
        self.connections += 1
        number = self.connections
        self.writers.add(writer)
        sent = 0
        try:
            while True:
                head = await reader.readuntil(b"\r\n\r\n")
                sent = await self.answer(head.decode("latin-1"), number, sent, reader, writer)
                if sent is None:
                    break
        except (asyncio.IncompleteReadError, ConnectionError, OSError):
            pass
        finally:
            self.log("conn %d closed" % number)
            self.writers.discard(writer)
            writer.close()

    async def answer(self, head, number, sent, reader, writer):
        """Returns the body bytes of the connection so far, or None when it is over."""
        lines = head.split("\r\n")
        headers = {}
        for line in lines[1:]:
            name, _, value = line.partition(":")
            headers[name.lower()] = value.strip()
        wanted = headers.get("range", "")
        self.met[self.mode] = self.met.get(self.mode, 0) + 1
        self.agents.add(headers.get("user-agent", ""))
        state = self.mode + (", network silences" if self.silences else "")
        self.log("conn %d %s range=%s %s" % (number, lines[0].split(" ")[0], wanted or "-", state))
        if self.mode == "reset":
            reset(writer)
            return None
        if self.mode == "mute":
            await silence(reader)
            return None

        total = len(self.data)
        status, first, last = 200, 0, total - 1
        if wanted.startswith("bytes=") and headers.get("if-range", '"v1"') == '"v1"':
            low, _, high = wanted[6:].partition("-")
            status, first, last = 206, int(low), min(int(high) if high else total - 1, total - 1)
            if last - first + 1 <= 8192:
                self.small += 1
        body = memoryview(self.data)[first : last + 1]
        fields = [
            "HTTP/1.1 %d Status" % status,
            "Content-Type: audio/mpeg",
            "Accept-Ranges: bytes",
            'ETag: "v1"',
            "Content-Length: %d" % len(body),
        ]
        if status == 206:
            fields.append("Content-Range: bytes %d-%d/%d" % (first, last, total))
        born, crawls, mode = self.freezes, self.crawls, self.mode
        writer.write(("\r\n".join(fields) + "\r\n\r\n").encode("latin-1"))
        await writer.drain()

        limit = len(body)
        if mode == "headers":
            limit = 0
        elif mode == "body":
            limit = min(limit // 2, BEFORE_THE_FREEZE)
        offset = 0
        self.answering += 1
        try:
            while offset < limit:
                size = min(128, limit - offset)
                if self.silences:
                    size = max(0, min(size, PASSES - sent - offset))
                if self.crawls != crawls:
                    await asyncio.sleep(size / self.trickle)
                else:
                    await self.pace(size)
                if self.freezes != born:
                    break
                if self.silences and (size == 0 or sent + offset >= PASSES):
                    self.silenced += 1
                    break
                if writer.is_closing():
                    return None
                writer.write(bytes(body[offset : offset + size]))
                await writer.drain()
                offset += size
        finally:
            self.answering -= 1
        if offset < len(body):
            self.log("conn %d silent after %d of %d bytes" % (number, offset, len(body)))
            await silence(reader)
            return None
        return sent + offset


async def silence(reader):
    """Says nothing until the client gives up."""
    while await reader.read(4096):
        pass


def reset(writer):
    """Closes with a TCP reset, not with a goodbye."""
    connection = writer.get_extra_info("socket")
    if connection is not None and not writer.is_closing():
        try:
            connection.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
        except OSError:
            pass  # macOS refuses when the other side has gone already
        writer.transport.abort()


async def main():
    path, speed, trickle = sys.argv[1:4]
    with open(path, "rb") as file:
        server = Server(file.read(), float(speed), float(trickle))
    listener = await asyncio.start_server(server.serve, "127.0.0.1", 0)
    print("port %d" % listener.sockets[0].getsockname()[1], flush=True)
    loop = asyncio.get_running_loop()
    while True:
        command = (await loop.run_in_executor(None, sys.stdin.readline)).strip()
        if not command:
            break
        if command == "report":
            report = {
                "met": server.met,
                "small": server.small,
                "silenced": server.silenced,
                "agents": sorted(server.agents),
            }
            print(json.dumps(report), flush=True)
        else:
            server.set(command)


# Ends without waiting for the frozen connections.
asyncio.run(main())
