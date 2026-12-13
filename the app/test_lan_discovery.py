import json
import socket
import threading
import time
import unittest
from types import SimpleNamespace

from mobile_api.lan_discovery import LanResponder, SERVICE


class _FakeAuth:
    server_id = "srv-test-123"
    server_name = "Test PC"


def _make_ctx(api_port=8443):
    return SimpleNamespace(auth=_FakeAuth(), api_port=api_port)


class _ResettingSocket:
    """Simulates Windows WinError 10054 (ConnectionResetError) on recvfrom()."""

    def __init__(self, valid_nonce: str):
        self._nonce = valid_nonce
        self._calls = 0
        self.sent = []
        self.replied = threading.Event()
        self.closed = False

    def recvfrom(self, _bufsize):
        self._calls += 1
        if self._calls == 1:
            raise ConnectionResetError(
                10054, "An existing connection was forcibly closed by the remote host"
            )
        if self._calls == 2:
            payload = json.dumps(
                {"service": SERVICE, "version": 1, "nonce": self._nonce}
            ).encode("utf-8")
            return payload, ("192.168.1.50", 54321)
        raise socket.timeout()

    def sendto(self, data, peer):
        self.sent.append((json.loads(data.decode("utf-8")), peer))
        self.replied.set()
        return len(data)

    def close(self):
        self.closed = True


class LanResponderTests(unittest.TestCase):
    def test_lan_responder_survives_windows_connection_reset_and_keeps_serving(self):
        nonce = "0123456789abcdef0123456789abcdef"
        fake_sock = _ResettingSocket(nonce)
        responder = LanResponder(_make_ctx(api_port=8443), bind="127.0.0.1", port=0)
        responder.socket = fake_sock
        responder.thread = threading.Thread(target=responder._run, daemon=True)
        responder.thread.start()
        try:
            self.assertTrue(
                fake_sock.replied.wait(timeout=2.0),
                "LanResponder died on ConnectionResetError instead of serving the next probe",
            )
            self.assertEqual(len(fake_sock.sent), 1)
            body, peer = fake_sock.sent[0]
            self.assertEqual(peer, ("192.168.1.50", 54321))
            self.assertEqual(body["nonce"], nonce)
            self.assertEqual(body["server_id"], "srv-test-123")
            self.assertEqual(body["port"], 8443)
        finally:
            responder.stop()

    def test_lan_responder_answers_real_loopback_udp_probe(self):
        responder = LanResponder(_make_ctx(api_port=8443), bind="127.0.0.1", port=0)
        self.assertTrue(responder.start())
        try:
            nonce = "fedcba9876543210fedcba9876543210"
            probe = json.dumps(
                {"service": SERVICE, "version": 1, "nonce": nonce}
            ).encode("utf-8")
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as client:
                client.settimeout(2.0)
                client.sendto(probe, ("127.0.0.1", responder.port))
                raw, _ = client.recvfrom(2048)
            reply = json.loads(raw.decode("utf-8"))
            self.assertEqual(reply["service"], SERVICE)
            self.assertEqual(reply["version"], 1)
            self.assertEqual(reply["nonce"], nonce)
            self.assertEqual(reply["server_id"], "srv-test-123")
            self.assertEqual(reply["name"], "Test PC")
            self.assertEqual(reply["port"], 8443)
        finally:
            responder.stop()
            # Ensure thread stopped cleanly
            deadline = time.monotonic() + 2.0
            while responder.thread and responder.thread.is_alive() and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertFalse(responder.thread.is_alive())


if __name__ == "__main__":
    unittest.main()
