"""Run only in scripts/check-codex's disposable networkless provider container."""
import http.server
import json
import runpy
import subprocess
import tempfile
import threading
import time
from pathlib import Path

inv = runpy.run_path('/opt/lockstep/invoker')
model = 'gpt-6.3-astra'
arguments = dict(read=dict(path='a'), list=dict(path='.'), search=dict(pattern='a'),
                 write=dict(path='b', content='one'), edit=dict(path='b', old_string='one', new_string='two'),
                 exec=dict(command='cat b'), list_mcp_resources={})


class Responses(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        calls = self.server.requests
        index = len(calls)
        calls.append(request)
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()

        def emit(t, **kw):
            data = json.dumps(dict(type=t, **kw))
            self.wfile.write(f'event: {t}\ndata: {data}\n\n'.encode())

        emit('response.created', response=dict(id='resp_1', status='in_progress'))
        if index < len(self.server.ops):
            op = self.server.ops[index]
            item = dict(type='function_call', name=op, arguments=json.dumps(arguments[op]),
                        call_id=f'call_{index}', id=f'fc_{index}')
            if op != 'list_mcp_resources':
                item['namespace'] = 'mcp__lockstep'
        else:
            item = dict(type='message', role='assistant', id='msg_1',
                        content=[dict(type='output_text', text='{"result":"ok"}')])
        emit('response.output_item.added', output_index=0, item=item)
        emit('response.output_item.done', output_index=0, item=item)
        emit('response.completed', response=dict(id='resp_1', status='completed', output=[item],
                                                 usage=dict(input_tokens=2, output_tokens=1, total_tokens=3)))


def probe(role, case, root, server):
    tools = list(inv['TOOLS'][:6 if role == 'Implementer' else 3])
    server.ops = ['list_mcp_resources'] if case == 'foreign' else tools
    server.requests = []
    name = 'offline-' + role + '-' + case
    channel = root/'channel'
    if case != 'startup':
        for sub in ('requests', 'results'):
            (channel/sub).mkdir(parents=True)
    schema = dict(type='object', properties=dict(result=dict(type='string')),
                  required=['result'], additionalProperties=False)
    argv, _, error = inv['codex_argv'](str(root), dict(model=model, tools=tools, system=role, schema=schema))
    assert not error
    # These switches belong exclusively to this fixture, never the exchange protocol.
    config = ['model_provider="fixture"', 'model_providers.fixture.name="Offline"',
              f'model_providers.fixture.base_url="http://127.0.0.1:{server.server_port}/v1"',
              'model_providers.fixture.wire_api="responses"', 'model_providers.fixture.requires_openai_auth=false']
    cmd = argv[:-1] + sum([['-c', x] for x in config], []) + ['-']
    with (root/'events.jsonl').open('wb') as out, (root/'stderr.txt').open('wb') as err:
        proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=out, stderr=err,
                                env=inv['environment'](name, {}, 'codex'), start_new_session=True)
        proc.stdin.write(b'fixture\n')
        proc.stdin.close()
        run = inv['Running'](str(root), proc, time.monotonic()+40, watch=True, tools=tools)
        seen = []
        while not inv['tend'](run, set(), set()):
            seq = len(seen)+1
            path = channel/'requests'/f'{seq}.json'
            if path.exists():
                op = tools[seq-1]
                assert json.loads(path.read_text()) == dict(v=1, seq=seq, op=op, args=arguments[op])
                seen.append(op)
                status = 'error' if case == 'operation-error' else 'ok'
                tmp = root/'reply'
                tmp.write_text(json.dumps(dict(seq=seq, host_outcome='completed')) + '\n' +
                               json.dumps(dict(seq=seq, status=status, stdout=f'marker-{seq}')))
                tmp.rename(channel/'results'/path.name)
            time.sleep(.02)
    receipt = json.loads((root/'exit.json').read_text())
    events = [json.loads(line) for line in (root/'events.jsonl').read_text().splitlines()]
    items = [e['item'] for e in events if e.get('item', {}).get('type') == 'mcp_tool_call']
    assert receipt['settled']
    if case == 'startup':
        assert not server.requests and receipt['outcome'] == 'integration-failed' and 'initialize' in receipt['detail']
    else:
        first = server.requests[0]
        assert first['model'] == model
        namespace = next(t for i in first['input'] if i['type'] == 'additional_tools'
                         for t in i['tools'] if t.get('name') == 'mcp__lockstep')
        assert sorted(t['name'] for t in namespace['tools']) == sorted(tools)
        if case == 'foreign':
            assert not seen and items[0]['server'] == 'codex' and receipt['outcome'] == 'integration-failed'
        else:
            assert seen == tools and receipt['code'] == 0 and events[-1]['type'] == 'turn.completed'
            assert all(i['server'] == 'lockstep' for i in items)
            assert [i['tool'] for i in items if i['status'] == (
                'failed' if case == 'operation-error' else 'completed')] == tools
            for n, req in enumerate(server.requests[1:], 1):
                assert any(i['type'] == 'function_call_output' and f'marker-{n}' in str(i) for i in req['input'])
    print(name, 'attempt=1', model, [(i['server'], i['tool'], i['status']) for i in items], receipt['outcome'])


assert subprocess.check_output(['codex', '--version']).strip() == b'codex-cli 0.177.4'
assert inv['bridge_check']() == 0
with http.server.ThreadingHTTPServer(('127.0.0.1', 0), Responses) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    for role, case in [('Planner', 'ok'), ('Implementer', 'ok'), ('Reviewer', 'operation-error'),
                       ('Implementer', 'foreign'), ('Planner', 'startup')]:
        with tempfile.TemporaryDirectory() as folder:
            probe(role, case, Path(folder), server)
    server.shutdown()
