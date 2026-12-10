#!/usr/bin/env python3
"""Deterministic active cancellation through the production stdio driver.

Build the test-only Tests/TransportProbe package, then pass its Probe executable.
No timing race with a fast language query can satisfy this test.
"""
import json
import os
import select
import subprocess
import sys


def run(binary):
    process = subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0)
    def send(method, params=None, id=None):
        message = dict(jsonrpc='2.0', method=method, params=params or {})
        if id is not None: message['id'] = id
        body = json.dumps(message).encode()
        process.stdin.write(f'Content-Length: {len(body)}\r\n\r\n'.encode() + body)
    def read(count):
        result = b''
        while len(result) < count:
            assert select.select([process.stdout], [], [], 5)[0], 'No response with stdin open'
            part = os.read(process.stdout.fileno(), count - len(result))
            assert part, 'Unexpected EOF'
            result += part
        return result
    def receive():
        header = b''
        while not header.endswith(b'\r\n\r\n'):
            header += read(1)
            assert len(header) <= 8192
        return json.loads(read(int(header.split(b':', 1)[1].strip())))
    try:
        send('initialize', id=1)
        assert receive()['result']['capabilities']['hoverProvider']
        uri = 'untitled:probe'
        send('textDocument/didOpen', dict(textDocument=dict(uri=uri, languageId='probe', version=1, text='x')))
        assert receive()['params']['version'] == 1
        send('textDocument/hover', dict(textDocument=dict(uri=uri), position=dict(line=0, character=0)), id='slow')
        assert select.select([process.stderr], [], [], 5)[0], 'Query never started'
        assert process.stderr.readline() == b'hover-started\n'
        send('$/cancelRequest', dict(id='slow'))
        reply = receive()
        assert reply['id'] == 'slow' and reply['error']['code'] == -32800
        send('textDocument/didChange', dict(textDocument=dict(uri=uri, version=2), contentChanges=[dict(text='y')]))
        assert receive()['params']['version'] == 2
        send('unknown', id='slow')  # Completed cancellation cannot poison ID reuse.
        assert receive()['error']['code'] == -32601
        send('shutdown', id=9)
        assert receive()['result'] is None
        send('exit')  # Deliberately keep stdin open until the server exits.
        assert process.wait(timeout=5) == 0
        assert process.stdout.read() == b''
        assert process.stderr.read() == b''
        print('Active stdio cancellation, later edits, ID reuse and exit with stdin open passed.')
    finally:
        if process.poll() is None: process.kill(); process.wait()
        process.stdin.close(); process.stdout.close(); process.stderr.close()


if __name__ == '__main__': run(sys.argv[1])
