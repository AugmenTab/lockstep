import contextlib
import copy
import io
import runpy
import unittest

compare = runpy.run_path('scripts/queue-evidence')['compare']


class Preservation(unittest.TestCase):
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
