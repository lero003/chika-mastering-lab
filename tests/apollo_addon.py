"""Exercise Apollo add-on download verification, cancellation and removal."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import hashlib
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
HELPER = ROOT / ".build/check-apollo-addon"
PAYLOAD = bytes(range(256)) * 1000
GOOD_SHA = hashlib.sha256(PAYLOAD).hexdigest()
BAD_SHA = "0" * 64
requests = 0


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        global requests
        requests += 1
        if self.path not in ("/model.gguf", "/model.gguf?nolength"):
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        if self.path == "/model.gguf":
            self.send_header("Content-Length", str(len(PAYLOAD)))
        else:
            self.send_header("Connection", "close")
            self.close_connection = True
        self.end_headers()
        try:
            for offset in range(0, len(PAYLOAD), 16_384):
                self.wfile.write(PAYLOAD[offset:offset + 16_384])
                self.wfile.flush()
                time.sleep(0.01)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def log_message(self, *_args):
        pass


class QuietServer(ThreadingHTTPServer):
    def handle_error(self, *_args):
        pass


def run(mode, root, sha=GOOD_SHA, path="/model.gguf"):
    result = subprocess.run(
        [str(HELPER), str(root), f"http://127.0.0.1:{server.server_port}{path}",
         str(len(PAYLOAD)), sha, mode],
        capture_output=True,
        text=True,
        timeout=60,
    )
    if result.stdout:
        print(result.stdout, end="")
    if result.stderr:
        print(result.stderr, end="", file=sys.stderr)
    result.check_returncode()


def files_in(root):
    return [path for path in root.rglob("*") if path.is_file()]


server = QuietServer(("127.0.0.1", 0), Handler)
server.daemon_threads = True
thread = threading.Thread(target=server.serve_forever, daemon=True)
thread.start()
try:
    with tempfile.TemporaryDirectory(prefix="Chika Apollo addon ") as directory:
        root = Path(directory)
        idle = root / "idle"
        before = requests
        run("idle", idle)
        assert requests == before, "creating the add-on model must not contact the network"
        print("PASS addon init is offline (no automatic request)")

        installed = root / "installed"
        run("install", installed)
        final = installed / "Addons/Apollo/apollo-orig.gguf"
        assert final.read_bytes() == PAYLOAD
        assert not [p for p in files_in(installed) if ".apollo-orig-" in p.name]
        print("PASS download, size and SHA-256 verification, atomic install")

        fallback = root / "fallback"
        run("fallback", fallback, path="/model.gguf?nolength")
        assert (fallback / "Addons/Apollo/apollo-orig.gguf").read_bytes() == PAYLOAD
        print("PASS download progress works without Content-Length")

        mismatch = root / "mismatch"
        run("mismatch", mismatch, BAD_SHA)
        assert not [p for p in files_in(mismatch) if p.suffix in (".gguf", ".part")]
        print("PASS hash mismatch rejected and temporary file removed")

        cancelled = root / "cancelled"
        run("cancel", cancelled)
        assert not [p for p in files_in(cancelled) if p.suffix in (".gguf", ".part")]
        print("PASS cancellation cleans up the temporary download")

        deleted = root / "deleted"
        run("delete", deleted)
        assert not (deleted / "Addons/Apollo").exists()
        assert not (deleted / "Addons").exists()
        print("PASS add-on deletion returns to the missing state")
finally:
    server.shutdown()
    server.server_close()
print("PASS Apollo add-on management suite")
