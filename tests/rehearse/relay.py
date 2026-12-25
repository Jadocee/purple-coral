"""The machine's side of a rehearsal's way out: a unix socket, bound into the
box's root Podman volume, whose every connection starts with one line,

  CONNECT <host>:<port>

and is joined to that host and port, through the proxy HTTPS_PROXY names, or
straight where none is set. It answers OK or a reason on one line, then passes
bytes both ways. TLS stays between the box and what answers it.

  relay.py SOCKET LOG [LIMIT]

LIMIT is how many connections are being opened at once, the rest waiting their
turn: a proxy may refuse a crowd. Those open already are not counted, since a
build leaves one behind for each file it fetched. A host that the file refused
beside SOCKET names, one a line, is not joined, as if it were down. Standard
library only.
"""
import asyncio
import base64
import os
import re
import sys
import time
from urllib.parse import unquote, urlsplit

NAME = re.compile(rb"CONNECT ([A-Za-z0-9](?:[A-Za-z0-9.-]{0,252})):(443)\n")
IDLE = 600


async def pipe(reader, writer, seen):
    try:
        while True:
            data = await asyncio.wait_for(reader.read(65536), IDLE)
            if not data:
                break
            seen[0] += len(data)
            writer.write(data)
            await writer.drain()
    except (OSError, asyncio.TimeoutError, asyncio.CancelledError):
        pass
    finally:
        try:
            writer.write_eof()
        except (OSError, RuntimeError):
            pass


def refused(path, host):
    try:
        with open(os.path.join(os.path.dirname(path) or ".", "refused")) as names:
            return host in names.read().split()
    except OSError:
        return False


async def way_out(host, port):
    proxy = urlsplit(os.environ.get("HTTPS_PROXY") or os.environ.get("https_proxy") or "")
    if not proxy.hostname:
        return await asyncio.open_connection(host, port)
    reader, writer = await asyncio.open_connection(proxy.hostname, proxy.port or 3128)
    head = "CONNECT %s:%d HTTP/1.1\r\nHost: %s:%d\r\n" % (host, port, host, port)
    if proxy.username:
        pair = "%s:%s" % (unquote(proxy.username), unquote(proxy.password or ""))
        head += "Proxy-Authorization: Basic %s\r\n" % base64.b64encode(pair.encode()).decode()
    writer.write((head + "\r\n").encode())
    answer = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), 60)
    status = answer.split(b"\r\n", 1)[0].decode(errors="replace")
    if " 200" not in status:
        writer.close()
        raise OSError("the proxy answered %s" % status)
    return reader, writer


async def main():
    path, log = sys.argv[1], open(sys.argv[2], "a", buffering=1)
    gate = asyncio.Semaphore(int(sys.argv[3]) if len(sys.argv) > 3 else 8)

    async def handle(reader, writer):
        try:
            line = await asyncio.wait_for(reader.readline(), 30)
        except (asyncio.TimeoutError, OSError, ValueError):
            writer.close()
            return
        asked = NAME.fullmatch(line)
        if not asked:
            writer.write(b"no CONNECT line\n")
            writer.close()
            return
        host, port = asked[1].decode(), int(asked[2])
        began, down, up = time.time(), [0], [0]
        async with gate:
            try:
                if refused(path, host):
                    raise OSError("as the rehearsal asked")
                out_reader, out_writer = await way_out(host, port)
                failed = None
            except (OSError, asyncio.TimeoutError, asyncio.IncompleteReadError) as exc:
                failed = exc
        if failed is not None:
            print("%s %s:%d refused %s" % (time.strftime("%H:%M:%S"), host, port, failed or type(failed).__name__), file=log)
            try:
                writer.write(b"refused\n")
                writer.close()
            except OSError:
                pass
            return
        writer.write(b"OK\n")
        try:
            await asyncio.gather(pipe(reader, out_writer, up), pipe(out_reader, writer, down))
        finally:
            for w in (writer, out_writer):
                try:
                    w.close()
                except OSError:
                    pass
        print("%s %s:%d %.1fs up %d down %d" % (time.strftime("%H:%M:%S"), host, port, time.time() - began, up[0], down[0]), file=log)

    if os.path.exists(path):
        os.unlink(path)
    server = await asyncio.start_unix_server(handle, path)
    os.chmod(path, 0o600)
    print("relay listening", flush=True)
    async with server:
        await server.serve_forever()


asyncio.run(main())
