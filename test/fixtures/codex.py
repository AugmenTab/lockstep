"""Native CLI stand-in for the isolated service test container only."""
import json
import subprocess
import sys
import time
from pathlib import Path

root = Path('/tmp/lockstep-codex-test')
if sys.argv[1] == 'login':
    if sys.argv[2] == 'status':
        if (root/'signed').exists():
            print('Logged in using ChatGPT')
            sys.exit(0)
        sys.exit(1)
    number = len(list(root.glob('login-*'))) + 1
    (root/f'login-{number}').touch()
    print('https://auth.openai.com/codex/device', flush=True)
    time.sleep(.25)
    print('ABCD-1234', flush=True)
    if number == 2:
        time.sleep(7)
        (root/'signed').touch()
        sys.exit(0)
    if number == 3:
        (root/'signed').unlink(missing_ok=True)
        time.sleep(6)
        sys.exit(1)
    for _ in range(600):
        if (root/'finish').exists():
            sys.exit(0 if (root/'signed').exists() else 1)
        time.sleep(.1)
    sys.exit(1)

assert sys.argv[1] == 'exec' and '--ignore-user-config' in sys.argv
assert sys.argv[sys.argv.index('--sandbox')+1] == 'read-only'
assert sys.argv[sys.argv.index('--model')+1] == 'gpt-6.3-astra'
schema = json.loads(Path(sys.argv[sys.argv.index('--output-schema')+1]).read_text())
assert schema['type'] == 'object' and schema['additionalProperties'] is False
if (root/'foreign').exists():
    print(json.dumps(dict(type='item.started', item=dict(type='mcp_tool_call',
          server='codex', tool='list_mcp_resources', status='in_progress'))), flush=True)
    time.sleep(30)
    sys.exit(1)
args = next(json.loads(a.partition('=')[2]) for a in sys.argv if a.startswith('mcp_servers.lockstep.args='))
channel = Path(args[1])
role, answer = json.loads((root/'answers').read_text().splitlines()[len(list(root.glob('called-*')))])
(root/('called-'+role)).touch()
assert args[3].split(',') == (['read','list','search'] + (['write','edit','exec'] if role == 'implement' else []))
with subprocess.Popen(['python3', str(Path(__file__).resolve().parents[2]/'runtime/provider/tool-bridge')] + args,
                      stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as bridge:
    def rpc(method, **params):
        bridge.stdin.write(json.dumps(dict(jsonrpc='2.0', id=1, method=method, params=params))+'\n')
        bridge.stdin.flush()
        return json.loads(bridge.stdout.readline())['result']

    def call(op, **arguments):
        result = rpc('tools/call', name=op, arguments=arguments)
        print(json.dumps(dict(type='item.completed', item=dict(type='mcp_tool_call', server='lockstep',
              tool=op, result=result, status='failed' if result['isError'] else 'completed'))), flush=True)
        if role != 'empty' and not (role == 'plan' and op == 'read'):
            assert not result['isError'], op
        return result['content'][0]['text']

    assert rpc('initialize')['serverInfo']['name'] == 'lockstep'
    assert [tool['name'] for tool in rpc('tools/list')['tools']] == args[3].split(',')
    call('list', path='.')
    if role == 'implement':
        call('write', path='done.txt', content='initial')
        call('edit', path='done.txt', old_string='initial', new_string='fixture-marker')
        assert 'fixture-marker' in call('exec', command='cat done.txt')
    read = call('read', path='done.txt')
    search = call('search', pattern='fixture-marker', path='.')
    if role in ('implement', 'review', 'accepted'):
        assert 'fixture-marker' in read and 'fixture-marker' in search
    if role != 'implement':
        # Bypass the bridge's list to challenge the service's own role check.
        path = channel/'requests/99.json'
        tmp = channel/'pending'
        tmp.write_text(json.dumps(dict(v=1, seq=99, op='exec', args=dict(command='exit 1'))))
        tmp.rename(path)
        reply = channel/'results/99.json'
        for _ in range(100):
            if reply.exists():
                break
            time.sleep(.1)
        assert json.loads(reply.read_text().splitlines()[0])['host_outcome'] == 'refused'
    bridge.stdin.close()
    bridge.wait(timeout=5)
print(json.dumps(dict(type='item.completed', item=dict(type='agent_message', text=json.dumps(answer)))))
print(json.dumps(dict(type='turn.completed', usage=dict(input_tokens=12, cached_input_tokens=0, output_tokens=4))))
