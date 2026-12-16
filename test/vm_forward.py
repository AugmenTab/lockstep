"""Exercise the guest readiness probe against the actual offline boundary."""
import runpy
import socketserver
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

    def test_failed(self):
        self.assertFalse(wait(self.address, 0.2))


if __name__ == "__main__":
    unittest.main()
