"""Konnect（KiCad の MCP サーバ）を標準入出力の JSON-RPC で呼ぶ小さな口（DR-178）。

KiCad のファイル（.kicad_sch、.kicad_pcb など）は、この口を通した Konnect の道具だけで変える（CLAUDE.md）。
実行ファイルは環境変数 KONNECT か、PATH の konnect。標準ライブラリだけを使う。
"""
import json
import os
import shutil
import subprocess


class KonnectError(Exception):
    pass


class Konnect:
    def __init__(self, exe=None):
        exe = exe or os.environ.get('KONNECT') or shutil.which('konnect')
        if not exe:
            raise KonnectError('Konnect が見つからない（環境変数 KONNECT に実行ファイルの場所を入れる）')
        self.p = subprocess.Popen([exe], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.nid = 0
        self.loaded = set()
        r = self._send('initialize', {'protocolVersion': '2025-06-18', 'capabilities': {},
                                      'clientInfo': {'name': 'fc85-schematic', 'version': '1'}})
        self.server = r['result'].get('serverInfo', {})
        self._send('notifications/initialized', notify=True)

    def _send(self, method, params=None, notify=False):
        msg = {'jsonrpc': '2.0', 'method': method}
        if params is not None:
            msg['params'] = params
        if not notify:
            self.nid += 1
            msg['id'] = self.nid
        self.p.stdin.write((json.dumps(msg, ensure_ascii=False) + '\n').encode('utf-8'))
        self.p.stdin.flush()
        if notify:
            return None
        while True:
            line = self.p.stdout.readline()
            if not line:
                raise KonnectError('Konnect が終わった')
            r = json.loads(line)
            if r.get('id') == self.nid:
                return r

    def load(self, *toolsets):
        need = [t for t in toolsets if t not in self.loaded]
        if need:
            self.call_args('load_toolset', {'name': need})
            self.loaded.update(need)

    def call(self, tool, **args):
        return self.call_args(tool, args)

    def call_args(self, name, args):
        r = self._send('tools/call', {'name': name, 'arguments': args})
        if 'error' in r:
            raise KonnectError(f'{name}: {r["error"]}')
        res = r['result']
        text = ''.join(c.get('text', '') for c in res.get('content', []))
        try:
            data = json.loads(text)
        except ValueError:
            data = {'text': text}
        if res.get('isError') or (isinstance(data, dict) and data.get('success') is False):
            raise KonnectError(f'{name}: {text[:600]}')
        return data

    def close(self):
        try:
            self.p.stdin.close()
            self.p.wait(timeout=10)
        except Exception:
            self.p.kill()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()
