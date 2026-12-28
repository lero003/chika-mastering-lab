"""Exercise BS-RoFormer add-on download verification, cancellation and removal."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import hashlib
import subprocess
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
HELPER = ROOT / ".build/check-stem-addon"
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


def run(mode, root, sha=GOOD_SHA, path="/model.gguf", env_extra=None):
    import os
    env = dict(os.environ)
    if env_extra:
        env.update(env_extra)
    result = subprocess.run(
        [str(HELPER), str(root), f"http://127.0.0.1:{server.server_port}{path}",
         str(len(PAYLOAD)), sha, mode],
        capture_output=True,
        text=True,
        timeout=60,
        env=env,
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
    with tempfile.TemporaryDirectory(prefix="Chika Stem addon ") as directory:
        root = Path(directory)
        idle = root / "idle"
        before = requests
        run("idle", idle)
        assert requests == before, "creating the stem add-on must not contact the network"
        print("PASS stem addon init is offline (no automatic request)")

        installed = root / "installed"
        run("install", installed)
        final = installed / "Addons/Stems/bs-roformer-ep368-q8_0.gguf"
        assert final.read_bytes() == PAYLOAD
        assert not [p for p in files_in(installed) if ".bs-roformer-" in p.name]
        print("PASS stem download, size and SHA-256 verification, atomic install")

        # Startup/reload verification now runs off the main actor.  The test
        # hook only adds a small delay so the pending state is observable.
        delay = {"CHIKA_TEST_STEM_VERIFY_DELAY_MS": "350"}
        verify_ok = root / "verify-ok"
        model = verify_ok / "Addons/Stems/bs-roformer-ep368-q8_0.gguf"
        model.parent.mkdir(parents=True)
        model.write_bytes(PAYLOAD)
        run("verify-ok", verify_ok, env_extra=delay)

        verify_corrupt = root / "verify-corrupt"
        model = verify_corrupt / "Addons/Stems/bs-roformer-ep368-q8_0.gguf"
        model.parent.mkdir(parents=True)
        model.write_bytes(bytes(reversed(PAYLOAD)))
        run("verify-corrupt", verify_corrupt, env_extra=delay)

        verify_delete = root / "verify-delete"
        model = verify_delete / "Addons/Stems/bs-roformer-ep368-q8_0.gguf"
        model.parent.mkdir(parents=True)
        model.write_bytes(PAYLOAD)
        run("verify-delete", verify_delete, env_extra=delay)

        verify_reinstall = root / "verify-reinstall"
        model = verify_reinstall / "Addons/Stems/bs-roformer-ep368-q8_0.gguf"
        model.parent.mkdir(parents=True)
        model.write_bytes(bytes(reversed(PAYLOAD)))
        run("verify-reinstall", verify_reinstall, env_extra=delay)
        print("PASS startup verification does not block and races are discarded")

        fallback = root / "fallback"
        run("fallback", fallback, path="/model.gguf?nolength")
        assert final.exists()
        assert (fallback / "Addons/Stems/bs-roformer-ep368-q8_0.gguf").read_bytes() == PAYLOAD
        print("PASS stem download progress without Content-Length")

        mismatch = root / "mismatch"
        run("mismatch", mismatch, BAD_SHA)
        assert not [p for p in files_in(mismatch) if p.suffix in (".gguf", ".part")]
        print("PASS stem hash mismatch rejected and temporary file removed")

        cancelled = root / "cancelled"
        run("cancel", cancelled)
        assert not [p for p in files_in(cancelled) if p.suffix in (".gguf", ".part")]
        print("PASS stem cancellation cleans up the temporary download")

        deleted = root / "deleted"
        run("delete", deleted)
        assert not (deleted / "Addons/Stems").exists()
        assert not (deleted / "Addons").exists()
        print("PASS stem add-on deletion returns to the missing state")

        corrupt = root / "corrupt"
        run("corrupt", corrupt)
        print("PASS stem corruption detected by SHA-256 on reload")
finally:
    server.shutdown()
    server.server_close()
print("PASS BS-RoFormer add-on management suite")
