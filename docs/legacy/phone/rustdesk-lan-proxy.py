#!/data/data/com.termux/files/usr/bin/python
"""Phone-side local TCP forwarder for one-tap RustDesk direct connections.

Phone RustDesk connects to 127.0.0.1:21119 (a fixed favorite). This daemon forwards
that TCP stream to the PC's RustDesk direct server at <pc-ip>:21118. The PC pushes its
current hotspot IP to the control port 21120 (TCP, or UDP unicast/broadcast) whenever
the hotspot gateway or PC address changes.
"""

import asyncio
import ipaddress
import os
import socket
import sys
import time
from pathlib import Path

WORK = Path.home() / ".rustdesk-lan"
TARGET_FILE = WORK / "target.txt"

PROXY_HOST = "127.0.0.1"
PROXY_PORT = 21119
CONTROL_PORT = 21120
PC_DIRECT_PORT = 21118
CONNECT_TIMEOUT = 5.0
BUFFER_SIZE = 65536

state = {"ip": None}


def log(message: str) -> None:
    stamp = time.strftime("%Y-%m-%d %H:%M:%S")
    print(f"[{stamp}] {message}", flush=True)


def valid_pc_ip(text: str) -> bool:
    try:
        addr = ipaddress.ip_address(text.strip())
    except ValueError:
        return False
    return (
        addr.version == 4
        and not addr.is_loopback
        and not addr.is_link_local
        and not addr.is_multicast
        and not addr.is_unspecified
        and not addr.is_reserved
    )


def load_target() -> None:
    try:
        text = TARGET_FILE.read_text(encoding="ascii").strip()
    except OSError:
        return
    if valid_pc_ip(text):
        state["ip"] = text
        log(f"restored target {text}:{PC_DIRECT_PORT}")


def set_target(ip: str, source: str) -> bool:
    ip = ip.strip()
    if not valid_pc_ip(ip):
        log(f"rejected invalid target {ip!r} from {source}")
        return False
    changed = state["ip"] != ip
    state["ip"] = ip
    try:
        tmp = TARGET_FILE.with_suffix(".tmp")
        tmp.write_text(ip + "\n", encoding="ascii")
        os.replace(tmp, TARGET_FILE)
    except OSError as exc:
        log(f"could not persist target: {exc}")
    if changed:
        log(f"target updated to {ip}:{PC_DIRECT_PORT} via {source}")
    return True


def set_nodelay(writer: asyncio.StreamWriter) -> None:
    sock = writer.get_extra_info("socket")
    if sock is not None:
        try:
            sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        except OSError:
            pass


async def pipe(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
    try:
        while True:
            data = await reader.read(BUFFER_SIZE)
            if not data:
                break
            writer.write(data)
            await writer.drain()
    except (ConnectionError, asyncio.CancelledError):
        pass
    finally:
        try:
            writer.write_eof()
        except (OSError, RuntimeError):
            pass


async def handle_proxy(client_reader: asyncio.StreamReader, client_writer: asyncio.StreamWriter) -> None:
    set_nodelay(client_writer)
    target = state["ip"]
    if not target:
        client_writer.close()
        try:
            await client_writer.wait_closed()
        except OSError:
            pass
        return

    try:
        pc_reader, pc_writer = await asyncio.wait_for(
            asyncio.open_connection(target, PC_DIRECT_PORT), timeout=CONNECT_TIMEOUT
        )
    except Exception as exc:  # noqa: BLE001 - log the real network error and close
        log(f"connect {target}:{PC_DIRECT_PORT} failed: {exc}")
        client_writer.close()
        try:
            await client_writer.wait_closed()
        except OSError:
            pass
        return

    set_nodelay(pc_writer)
    up = asyncio.create_task(pipe(client_reader, pc_writer))
    down = asyncio.create_task(pipe(pc_reader, client_writer))
    try:
        done, pending = await asyncio.wait({up, down}, return_when=asyncio.FIRST_COMPLETED)
        for task in pending:
            task.cancel()
        if pending:
            await asyncio.gather(*pending, return_exceptions=True)
        for task in done:
            exc = task.exception()
            if exc is not None:
                log(f"proxy pipe ended: {exc}")
    finally:
        for writer in (pc_writer, client_writer):
            try:
                writer.close()
            except OSError:
                pass


async def handle_control(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
    try:
        line = await asyncio.wait_for(reader.readline(), timeout=2.0)
        parts = line.decode("ascii", "ignore").strip().split()
        if len(parts) == 2 and parts[0].upper() == "SET":
            if set_target(parts[1], f"tcp {writer.get_extra_info('peername')}"):
                reply = f"OK {state['ip']}\n"
            else:
                reply = "ERR invalid ip\n"
        elif len(parts) == 1 and parts[0].upper() == "GET":
            reply = f"TARGET {state['ip'] or '-'}\n"
        else:
            reply = "ERR\n"
        writer.write(reply.encode("ascii"))
        await writer.drain()
    except Exception as exc:  # noqa: BLE001 - control socket must never kill the daemon
        log(f"tcp control error: {exc}")
    finally:
        writer.close()
        try:
            await writer.wait_closed()
        except OSError:
            pass


class ControlUdp(asyncio.DatagramProtocol):
    def connection_made(self, transport: asyncio.BaseTransport) -> None:
        self.transport = transport

    def datagram_received(self, data: bytes, addr) -> None:
        try:
            parts = data.decode("ascii", "ignore").strip().split()
            if len(parts) == 2 and parts[0].upper() == "SET":
                if set_target(parts[1], f"udp {addr[0]}"):
                    reply = f"OK {state['ip']}\n"
                else:
                    reply = "ERR invalid ip\n"
            elif len(parts) == 1 and parts[0].upper() == "GET":
                reply = f"TARGET {state['ip'] or '-'}\n"
            else:
                reply = "ERR\n"
            self.transport.sendto(reply.encode("ascii"), addr)
        except Exception as exc:  # noqa: BLE001
            log(f"udp control error: {exc}")


async def main() -> None:
    WORK.mkdir(parents=True, exist_ok=True)
    load_target()

    loop = asyncio.get_running_loop()
    udp_transport, _ = await loop.create_datagram_endpoint(
        ControlUdp, local_addr=("0.0.0.0", CONTROL_PORT)
    )
    control_server = await asyncio.start_server(handle_control, "0.0.0.0", CONTROL_PORT)
    proxy_server = await asyncio.start_server(
        handle_proxy, PROXY_HOST, PROXY_PORT, reuse_address=True
    )

    target = f"{state['ip']}:{PC_DIRECT_PORT}" if state["ip"] else "(waiting for PC push)"
    log(
        f"ready: favorite {PROXY_HOST}:{PROXY_PORT} -> {target}; "
        f"control tcp/udp 0.0.0.0:{CONTROL_PORT}"
    )
    try:
        async with control_server, proxy_server:
            await asyncio.Future()
    finally:
        udp_transport.close()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        sys.exit(0)
