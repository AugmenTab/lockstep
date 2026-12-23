import contextlib
import copy
import io
import runpy
import unittest
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

api = runpy.run_path('scripts/queue-evidence')
compare = api['compare']
database = '--database' in sys.argv
if database:
    sys.argv.remove('--database')


class Preservation(unittest.TestCase):
    @unittest.skipUnless(database, 'pass --database for disposable PostgreSQL')
    def test_database(self):
        os.umask(0o077)
        with tempfile.TemporaryDirectory(dir='.local') as directory:
            folder = Path(directory).resolve()
            source = api['start_copy']()
            try:
                cid = api['verify'](source)
                for fixture in ('r4-database','queue-evidence'):
                    with Path('test/fixtures/'+fixture+'.sql').open('rb') as f:
                        api['run']('docker','exec','-i',cid,'psql','-Xq','-U','lockstep','-v','ON_ERROR_STOP=1',stdin=f)
                project = api['select'](cid,'Started')
                api['save'](folder/'instance.json',dict(project=project))
                before = api['snapshot'](cid,project)
                self.assertEqual(len(before['work_unit']),42)
                for table in ['notice_read','invocation','briefing','provider_account','engineering_run','work_unit_dependency']:
                    self.assertTrue(before[table],table)
                api['run']('scripts/db','backup',env=dict(os.environ,LOCKSTEP_DB_CONTAINER=cid,
                    LOCKSTEP_DB_USER='lockstep',LOCKSTEP_DB_NAME='lockstep',LOCKSTEP_BACKUP_DIR=str(folder)))
            finally:
                api['run']('docker','rm','-f',source['container'])
            receipt = folder/'receipt'
            def command(*args):
                return api['run']('scripts/queue-evidence',*map(str,args))
            # Rehearse a new transitive prerequisite on a disposable restore.
            command('rehearse', folder)
            delta = json.loads((folder/'delta.json').read_text())
            units = before['work_unit']
            backlog = sorted([k for k,v in units.items() if v['queue_column']=='backlog'],key=lambda k:units[k]['position'])
            u,v = backlog[-1],backlog[0]
            delta.update(reviewed=True,add=[dict(unit=u,requires=v,kind='technical',revision=units[u]['revision'],reason='synthetic test')])
            validate = api['preview']
            link = delta['add'][0]
            for invalid in [dict(delta,project='other'),dict(delta,baseline='stale'),
                            dict(delta,add=[dict(link,reason=' ')]),dict(delta,add=[dict(link,revision=-1)]),
                            dict(delta,add=[dict(link,requires='missing')]),dict(delta,add=[link,link]),
                            dict(delta,add=[dict(link,unit=v,requires=u,revision=units[v]['revision'])]),
                            dict(delta,add=[dict(link,kind='unknown')]),dict(delta,unresolved=['ambiguous'])]:
                with self.assertRaises(ValueError):
                    validate(before,invalid)
            review = api['evidence'](before,validate(before,delta))
            self.assertEqual(len(review['rows']),42)
            self.assertTrue(any('Preserve accepted' in row['transition'] for row in review['rows']))
            (folder/'delta.json').write_text(json.dumps(delta))
            command('rehearse',folder)
            self.assertEqual(len(list(folder.glob('receipt-*.json'))),1)
            command('rehearse',folder)
            self.assertEqual(len(list(folder.glob('receipt-*.json'))),1)
            audited=json.loads(next(folder.glob('receipt-*.json')).read_text())
            self.assertTrue((folder/('guarded-'+audited['transaction_sha256']+'.sql')).exists())
            self.assertTrue(audited['rollback_verified'])
            command('restore',folder,receipt)
            try:
                cid = api['verify'](json.loads(receipt.read_text()))
                def change(query):
                    api['run']('docker','exec',cid,'psql','-Xq','-U','lockstep','-v','ON_ERROR_STOP=1','-c',query)
                first = folder/'before'
                command('export',receipt,first)
                compare(before,json.loads(first.read_text()))
                change("ALTER TABLE engineering_run ADD COLUMN answer_revision integer")
                upgraded = folder/'upgraded'
                command('export',receipt,upgraded)
                expected = folder/'expected'
                with self.assertRaises(subprocess.CalledProcessError):
                    command('compare',first,upgraded,'--report',expected)
                self.assertEqual(json.loads(expected.read_text()),[dict(path=['engineering_run',key,'answer_revision'],
                    before=[],after=[None]) for key in before['engineering_run']])
                command('compare',first,upgraded,'--allow',expected)
                # Phase B changes only these two nullable fields on populated tables.
                change("ALTER TABLE engineer ADD COLUMN defaults jsonb; "
                       "ALTER TABLE provider_account ADD COLUMN incident text")
                migrated = folder/'phase-b'
                command('export',receipt,migrated)
                delta = folder/'phase-b-delta'
                api['save'](delta, [dict(path=[table,key,column], before=[], after=[None])
                                   for table,column in [('engineer','defaults'),('provider_account','incident')]
                                   for key in before[table]])
                command('compare',upgraded,migrated,'--allow',delta)
                compare(json.loads(upgraded.read_text()), json.loads(migrated.read_text()),
                        json.loads(delta.read_text()))
                for n,statement in enumerate([
                        "UPDATE work_unit SET acceptance='' WHERE queue_column='backlog'",
                        "DELETE FROM work_unit_dependency",
                        "UPDATE work_unit SET id=gen_random_uuid() WHERE queue_column='backlog'"]):
                    change(statement)
                    after = folder/str(n)
                    command('export',receipt,after)
                    with self.assertRaises(subprocess.CalledProcessError):
                        command('compare',upgraded,after,'--allow',delta)
                replaced = json.loads(after.read_text())
                with self.assertRaises(SystemExit):
                    compare(before,replaced,list(api['differences'](before,replaced)))
            finally:
                command('close',receipt)

    def test_identity_and_history(self):
        units = {str(i): dict(title="Duplicate", acceptance="Build", position=i,
                              source_message_id=i // 6, source_proposal_index=i % 6,
                              queue_column="ready" if i else "needs-attention")
                 for i in range(42)}
        before = dict(work_unit=units, order=list(units),
                      work_unit_dependency={"link": dict(unit_id="1", prerequisite_id="0")},
                      engineering_run={"run": dict(unit_id="0", stage="attention")})
        with contextlib.redirect_stdout(io.StringIO()):
            compare(before, copy.deepcopy(before))
            reordered = copy.deepcopy(before)
            reordered["order"][:2] = ["1","0"]
            swaps = [dict(path=["order","0"],before=[0],after=[1]),
                     dict(path=["order","1"],before=[1],after=[0])]
            compare(before,reordered,swaps)
            with self.assertRaises(SystemExit):
                compare(before,reordered,swaps[:1])
            for change in [
                lambda d: d["work_unit"].update(other=d["work_unit"].pop("1")),
                lambda d: d["order"].reverse(),
                lambda d: d["work_unit"]["3"].update(position=8),
                lambda d: d["work_unit"]["4"].update(acceptance=""),
                lambda d: d["engineering_run"].clear(),
                lambda d: d["work_unit_dependency"].clear(),
            ]:
                after = copy.deepcopy(before)
                change(after)
                with self.assertRaises(SystemExit):
                    compare(before, after)


if __name__ == '__main__':
    unittest.main()
