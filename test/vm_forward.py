"""Exercise the guest readiness probe against the actual offline boundary."""
import runpy
import socket
import socketserver
import subprocess
import tempfile
from pathlib import Path
from unittest.mock import patch
import threading
import unittest

wait = runpy.run_path("runtime/vm/probe-forward")["wait"]
Boundary = runpy.run_path("runtime/provider/egress")["Boundary"]


class ForwardTest(unittest.TestCase):
    def setUp(self):
        self.server = socketserver.TCPServer(("127.0.0.1", 0), Boundary, bind_and_activate=False)
        self.addCleanup(self.server.server_close)
        self.server.server_bind()
        self.address = self.server.server_address

    def start(self):
        self.server.server_activate()
        worker = threading.Thread(target=self.server.serve_forever, args=(0.05,))
        worker.start()
        self.addCleanup(worker.join)
        self.addCleanup(self.server.shutdown)

    def test_offline(self):
        self.assertFalse(Boundary.allowed)
        self.start()
        self.assertTrue(wait(self.address, 0))

    def test_delayed(self):
        self.assertFalse(wait(self.address, 0))
        timer = threading.Timer(0.2, self.start)
        timer.start()
        self.addCleanup(timer.join)
        self.assertTrue(wait(self.address, 3))

    def test_vm_package_policy(self):
        # Exercise the actual launcher parser, including existing custom/offline files.
        with tempfile.TemporaryDirectory() as directory:
            policy = Path(directory) / "vm-network.allow"
            def targets():
                return subprocess.check_output(
                    ["bash", "-c", 'data_dir="$1"; instance=test; source runtime/vm/vms.sh; vm_allow_targets', "test", directory],
                    text=True).split(",")
            defaults = targets()
            for host in ["hackage.haskell.org", "hackage-content.haskell.org", "hackage.fpcomplete.com",
                         "objects-us-east-1.dream.io"]:
                self.assertIn(host + ":443", defaults)
                self.assertIn(host + ":80", defaults)
            self.assertNotIn("@public-https:443", defaults)
            policy.write_text("")
            self.assertEqual([""], targets())
            policy.write_text("custom.example\n")
            self.assertEqual(["custom.example:443", "custom.example:80"], targets())
            policy.write_text("@public-https\n")
            self.assertEqual(["@public-https:443"], targets())

    def test_public_https_rejected_for_provider_and_unrestricted_dns(self):
        for args in [["--listen", "unix:./.local/test-unused-public-https.sock", "--http", "--public-only"],
                     ["--listen", "127.0.0.1:0", "--http"]]:
            result = subprocess.run(
                ["python3", "runtime/provider/egress", "serve", "--allow", "@public-https:443", *args],
                timeout=3, capture_output=True)
            self.assertEqual(2, result.returncode)
            self.assertIn(b"requires the public-only VM boundary", result.stderr)

    def test_public_https_checks_dns_and_keeps_other_ports_closed(self):
        self.server.RequestHandlerClass = type("VM", (Boundary,), {
            "http": True, "public_only": True, "allowed": {"@public-https:443"}})
        self.start()
        def connect(target):
            with socket.create_connection(self.address, timeout=3) as client:
                client.sendall(("CONNECT " + target + " HTTP/1.1\r\n\r\n").encode())
                return client.recv(1024)
        results = [(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("1.1.1.1", 443))]
        original = socket.getaddrinfo
        def resolve(host, port, *args, **kwargs):
            if host == self.address[0]:
                return original(host, port, *args, **kwargs)
            return results
        with patch("time.sleep") as backoff, patch("socket.getaddrinfo", side_effect=resolve), patch.dict(
                Boundary.connect.__globals__, {"connect_checked": self.checked}):
            for name in ["hackage.haskell.org", "downloads.new-language.example"]:
                self.assertIn(b"502", connect(name + ":443"))
            self.assertEqual(6, self.reached)
            self.assertEqual([1, 3, 1, 3], [call.args[0] for call in backoff.call_args_list])
            results.append((socket.AF_INET, socket.SOCK_STREAM, 6, "", ("169.254.169.254", 443)))
            for target in ["mixed.example:443", "localhost:443", "127.0.0.1:443",
                           "downloads.example:80", "downloads.example:22", "a@b.example:443"]:
                self.assertIn(b"403", connect(target))
            self.assertEqual(6, self.reached)

    reached = 0

    def test_transient_dns_then_connect_failure(self):
        # No external DNS or registry. The successful tunnel forwards one
        # request, pinned to the address from the only successful answer.
        self.server.RequestHandlerClass = type("VM", (Boundary,), {
            "http": True, "public_only": True, "allowed": {"registry.example:443"}})
        self.start()
        address = [(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("1.1.1.1", 443))]
        peer, tunnel = socket.socketpair()
        with peer, tunnel, socket.create_connection(self.address, timeout=3) as client:
            with patch("time.sleep") as backoff, patch("socket.getaddrinfo", side_effect=[
                    socket.gaierror(socket.EAI_AGAIN, "temporary DNS outage"), address]) as dns, patch.dict(
                    Boundary.connect.__globals__, {"connect_checked": self.fail_then_connect(tunnel)}):
                client.sendall(b"CONNECT registry.example:443 HTTP/1.1\r\n\r\n")
                self.assertIn(b"200 Connection established", client.recv(1024))
                self.assertEqual(2, dns.call_count)
                self.assertEqual(2, self.reached)
                self.assertEqual([1, 3], [call.args[0] for call in backoff.call_args_list])

    def fail_then_connect(self, tunnel):
        def attempt(addresses, port):
            if self.reached == 0:
                self.checked(addresses, port)
            self.assertEqual([(socket.AF_INET, "1.1.1.1")], addresses)
            self.reached += 1
            return tunnel, "1.1.1.1"
        return attempt

    def checked(self, addresses, port):
        self.assertEqual([(socket.AF_INET, "1.1.1.1")], addresses)
        self.assertEqual(443, port)
        self.reached += 1
        raise OSError("no external network in unit tests")

    def test_failed(self):
        self.assertFalse(wait(self.address, 0.2))


if __name__ == "__main__":
    unittest.main()
