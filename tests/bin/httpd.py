"""A tiny HTTP server for tests/releases.sh: serves a directory tree on 127.0.0.1.

  httpd.py <root> <port-file>

It writes its port to <port-file> once it listens. Two sidecar files change the answer for a file:
  <file>.code     the answer is this HTTP status (for GET and HEAD), whatever the file holds;
  <file>.endless  a GET sends 200 and then zeros slowly and forever, and a Range header is ignored,
                  like a server that would make a client download a whole SDK; HEAD answers 200.
"""
import functools
import http.server
import os
import sys
import time


class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send_head(self):
        path = self.translate_path(self.path)
        if os.path.isfile(path + ".code"):
            with open(path + ".code") as f:
                self.send_error(int(f.read().strip()))
            return None
        return super().send_head()

    def do_GET(self):
        path = self.translate_path(self.path)
        if os.path.isfile(path + ".endless"):
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.end_headers()
            try:
                while True:
                    self.wfile.write(b"\0" * 65536)
                    self.wfile.flush()
                    time.sleep(0.05)
            except OSError:
                return
        super().do_GET()


def main():
    root, port_file = sys.argv[1], sys.argv[2]
    handler = functools.partial(Handler, directory=root)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    with open(port_file + ".tmp", "w") as f:
        f.write(str(server.server_address[1]))
    os.rename(port_file + ".tmp", port_file)
    server.serve_forever()


main()
