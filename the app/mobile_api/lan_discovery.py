"""Small LAN-only UDP discovery. Announcements never carry credentials or pins."""
import ipaddress
import json
import re
import socket
import threading
import time

SERVICE = 'antigravity-mobile'
DISCOVERY_PORT = 8445


def private_v4(host):
    try:
        ip = ipaddress.IPv4Address(host)
        return any(ip in ipaddress.IPv4Network(block) for block in
                   ('10.0.0.0/8','172.16.0.0/12','192.168.0.0/16','169.254.0.0/16','127.0.0.0/8'))
    except ValueError: return False


class LanResponder:
    def __init__(self, ctx, *, bind='0.0.0.0', port=DISCOVERY_PORT, log=print):
        self.ctx, self.bind, self.port, self.log = ctx, bind, port, log
        self.socket = None
        self.thread = None
        self.stopped = threading.Event()

    def _open_socket(self):
        connection = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            connection.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
            # On Windows, an ICMP Port Unreachable from a phone that closed its
            # discovery socket surfaces on the next recvfrom() as WinError 10054
            # (ConnectionResetError). Disable SIO_UDP_CONNRESET so it never kills
            # or disrupts the discovery loop.
            sio_udp_connreset = getattr(socket, 'SIO_UDP_CONNRESET', None)
            if sio_udp_connreset is not None:
                try:
                    connection.ioctl(sio_udp_connreset, False)
                except OSError:
                    pass
            connection.bind((self.bind, self.port))
            connection.settimeout(0.5)
            return connection
        except BaseException:
            connection.close()
            raise

    def start(self):
        try:
            connection = self._open_socket()
            self.socket = connection
            self.port = connection.getsockname()[1]
            self.thread = threading.Thread(target=self._run, name='lan-discovery', daemon=True)
            self.thread.start()
            return True
        except OSError as error:
            self.log(f'[discovery] UDP unavailable: {error}; QR/manual connection still works.')
            return False

    def _rebind_socket(self):
        old = self.socket
        self.socket = None
        if old is not None:
            try:
                old.close()
            except OSError:
                pass
        if self.stopped.is_set():
            return False
        try:
            self.socket = self._open_socket()
            return True
        except OSError:
            return False

    def _run(self):
        window, count = time.monotonic(), 0
        while not self.stopped.is_set():
            sock = self.socket
            if sock is None:
                if self.stopped.wait(1.0):
                    break
                self._rebind_socket()
                continue
            try:
                raw, peer = sock.recvfrom(1025)
                if time.monotonic() - window >= 1:
                    window, count = time.monotonic(), 0
                count += 1
                if count > 40 or len(raw) > 1024 or not private_v4(peer[0]):
                    continue
                request = json.loads(raw)
                if (not isinstance(request, dict) or request.get('service') != SERVICE
                        or request.get('version') != 1
                        or re.fullmatch(r'[a-f0-9]{32}', str(request.get('nonce', ''))) is None):
                    continue
                response = {'service': SERVICE, 'version': 1, 'nonce': request['nonce'],
                    'server_id': self.ctx.auth.server_id, 'name': self.ctx.auth.server_name[:128],
                    'port': self.ctx.api_port}
                try:
                    sock.sendto(json.dumps(response).encode('utf-8'), peer)
                except OSError:
                    continue
            except (ValueError, UnicodeError):
                continue
            except socket.timeout:
                continue
            except ConnectionResetError:
                # Transient Windows ICMP Port Unreachable (WinError 10054): keep serving.
                continue
            except OSError:
                if self.stopped.is_set():
                    break
                if self.stopped.wait(0.5):
                    break
                self._rebind_socket()

    def stop(self):
        self.stopped.set()
        sock = self.socket
        self.socket = None
        if sock:
            try:
                sock.close()
            except OSError:
                pass
        if self.thread:
            self.thread.join(timeout=2)


class NetworkMonitor:
    def __init__(self, ctx, discovery, *, addresses, mdns=True, fixed_host=None):
        self.ctx,self.discovery,self.addresses,self.mdns,self.fixed_host = ctx,discovery,addresses,mdns,fixed_host
        self.stopped = threading.Event()
        self.thread = None
        self.previous = None
        self._mdns_failed = False
        self._next_mdns_retry = 0

    def refresh(self):
        current = list(dict.fromkeys(([self.fixed_host] if self.fixed_host else []) + self.addresses()))
        self.ctx.host_addresses = current
        # A route-priority change updates the QR's preferred address, but does
        # not require tearing down multicast sockets for the same interfaces.
        changed = self.previous is None or set(current) != set(self.previous)
        retry = (self._mdns_failed or getattr(self.discovery, 'restart_requested', False))
        if changed or (retry and time.monotonic() >= self._next_mdns_retry):
            self.previous = current
            if self.mdns:
                # A disconnected Windows adapter can keep its IP while its UDP
                # transport fails. Rebuild even when the address set is unchanged,
                # but limit retries when multicast remains unavailable.
                self._next_mdns_retry = time.monotonic() + 30
                self.discovery.stop()
                self._mdns_failed = False
                if current:
                    self._mdns_failed = self.discovery.start(
                        name=self.ctx.auth.server_name,server_id=self.ctx.auth.server_id,
                        api_version=self.ctx.api_version,port=self.ctx.api_port,addresses=current) is False

    def start(self):
        self.refresh()
        def run():
            while not self.stopped.wait(3):
                try: self.refresh()
                except OSError: pass
        self.thread = threading.Thread(target=run,name='network-addresses',daemon=True)
        self.thread.start()

    def stop(self):
        self.stopped.set()
        if self.thread: self.thread.join(timeout=4)
