#!/usr/bin/env python3
"""Copy Image's page.imageData on a page opened from disk (#1167).

A picture on a file:// page is read by that page's own renderer, so a page
from the web still gets no file of this Mac's.

Usage: image_data_file.py YABCORE_EXECUTABLE
Exit 0: the local picture came whole and the web pages' requests got nothing.
"""
import http.server
import json
import os
from pathlib import Path
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
from run import wait_socket

SIDE = 128


def png():
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
    rows = b''.join(b'\0' + b''.join(bytes((x * 2, y * 2, 90)) for x in range(SIDE)) for y in range(SIDE))
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', SIDE, SIDE, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b''))


PICTURE = png()


class Fixture(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        picture = self.path == '/sample.png'
        data = PICTURE if picture else b'<!doctype html><title>Web</title><img src="/sample.png">'
        self.send_response(200)
        self.send_header('Content-Type', 'image/png' if picture else 'text/html')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *_):
        pass


def main():
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Fixture)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    web = f'http://127.0.0.1:{server.server_port}'
    helper = None
    results = {}
    with tempfile.TemporaryDirectory(prefix='yci-', dir='/tmp') as temporary:
        directory = Path(temporary).resolve()
        site = directory / 'a site'
        site.mkdir()
        (site / 'sample.png').write_bytes(PICTURE)
        (site / 'index.html').write_text('<!doctype html><a href="sample.png"><img src="sample.png" alt="Sample"></a>')
        endpoint = directory / 'core.sock'
        try:
            helper = subprocess.Popen([sys.argv[1], f'--socket={endpoint}', f'--data-root={directory / "data"}',
                                       '--no-sandbox', '--use-mock-keychain', '--no-default-browser-check'],
                                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            wait_socket(endpoint, helper)
            peer = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            peer.settimeout(30)
            peer.connect(str(endpoint))
            reader = peer.makefile('rb')
            seq = 0

            def ask(method, params=None):
                nonlocal seq
                seq += 1
                peer.sendall((json.dumps({'v': 1, 'id': str(seq), 'method': method, 'params': params or {}}) + '\n').encode())
                while True:
                    line = reader.readline()
                    if not line:
                        raise ConnectionError('YabCore disconnected')
                    message = json.loads(line)
                    if message.get('id') == str(seq) and 'event' not in message:
                        return message

            def ready(tab, url):
                end = time.monotonic() + 30
                while time.monotonic() < end:
                    state = ask('tab.state', {'tab': tab})['result']
                    if state.get('devToolsReady') and state.get('hasDocument') and not state.get('loading') and state.get('url') == url:
                        return tab
                    time.sleep(.1)
                raise RuntimeError('page not ready: ' + json.dumps(state)[:400])

            def page(url):
                return ready(ask('tab.create', {'profile': 'pictures', 'url': url})['result']['tab'], url)

            def picture(tab, url):
                answer = ask('page.imageData', {'tab': tab, 'url': url, 'delivery': 'file'})
                if 'error' in answer:
                    return answer['error']
                Path(answer['result']['file']).unlink()
                return [answer['result']['width'], answer['result']['height']]

            ask('hello')
            ask('profile.open', {'profile': 'pictures'})
            file = (site / 'sample.png').as_uri()
            local, remote = page((site / 'index.html').as_uri()), page(web + '/')
            results['file page, its picture'] = picture(local, file)
            results['web page, its picture'] = picture(remote, web + '/sample.png')
            results['web page, a file'] = picture(remote, file)
            ask('tab.navigate', {'tab': local, 'url': web + '/'})
            results['web page after a file page, a file'] = picture(ready(local, web + '/'), file)
            ask('shutdown')
            helper.wait(timeout=20)
        finally:
            if helper and helper.poll() is None:
                os.killpg(helper.pid, signal.SIGKILL)
            server.shutdown()
    print(json.dumps(results, indent=2))
    whole = [SIDE, SIDE]
    ok = (results['file page, its picture'] == whole and results['web page, its picture'] == whole
          and not isinstance(results['web page, a file'], list)
          and not isinstance(results['web page after a file page, a file'], list))
    sys.exit(0 if ok else 1)


if __name__ == '__main__':
    main()
