import json
import runpy
import tempfile
import unittest
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
from time import monotonic, sleep

runtime = runpy.run_path('runtime/provider/invoker')
Bridge = runpy.run_path('runtime/provider/tool-bridge')['Bridge']


class Provider(unittest.TestCase):
    def test_chunks_and_final(self):
        for item, reason in [
            (dict(type='command_execution'), 'prohibited native tool command_execution'),
            (dict(type='future'), 'unknown stream item'),
            (dict(type='mcp_tool_call', server='codex', tool='read'), 'unauthorized MCP server codex'),
            (dict(type='mcp_tool_call', server='lockstep', tool='exec'), 'unauthorized MCP tool'),
            (dict(type='mcp_tool_call', server='lockstep', tool='list'), None),
        ]:
            with tempfile.TemporaryDirectory() as folder:
                run = runtime['Running'](folder, None, 0, tools=['list'])
                check = runtime['forbidden_item']
                with (Path(folder)/'events.jsonl').open('ab', buffering=0) as stream:
                    for byte in json.dumps(dict(type='item.completed', item=item)).encode():
                        stream.write(bytes([byte]))
                        self.assertIsNone(check(run))
                    self.assertEqual(check(run, final=True), reason)

    def test_final_read_and_transport(self):
        with tempfile.TemporaryDirectory() as folder:
            run = runtime['Running'](folder, None, 0, tools=['list'])
            check = runtime['forbidden_item']
            self.assertEqual(check(run, final=True), 'unreadable stream')
            path = Path(folder)/'events.jsonl'
            failed = dict(type='mcp_tool_call', server='lockstep', tool='list', status='failed')
            path.write_text(json.dumps(dict(type='item.completed', item=failed)))
            self.assertEqual(check(run, final=True), 'MCP transport failure')
            path.write_bytes(b'')
            self.assertEqual(check(run, final=True), 'truncated stream')

    def test_bridge_with_controlled_responder(self):
        with tempfile.TemporaryDirectory() as folder, ThreadPoolExecutor(1) as pool:
            root = Path(folder)
            for directory in ('requests', 'results'):
                (root/directory).mkdir()
            bridge = Bridge(folder, ['list', 'read', 'search'], 3)
            self.assertEqual([tool['name'] for tool in bridge.tools()], bridge.ops)
            self.assertTrue(bridge.call('exec', {}, 0)['isError'])
            for seq, op in enumerate(bridge.ops, 1):
                future = pool.submit(bridge.call, op, {}, seq)
                path = root/'requests'/f'{seq}.json'
                end = monotonic()+2
                while not path.exists() and monotonic() < end:
                    sleep(.01)
                self.assertEqual(json.loads(path.read_text())['op'], op)
                tmp = root/'reply'
                tmp.write_text(json.dumps(dict(seq=seq, host_outcome='completed'))+'\n'+
                               json.dumps(dict(seq=seq, status='ok', stdout='marker')))
                tmp.rename(root/'results'/path.name)
                self.assertIn('marker', future.result()['content'][0]['text'])


if __name__ == '__main__':
    unittest.main()
