-- Extend the repository's R4 service snapshot, including its accepted
-- run, contracts, invocation ledger and technical edge.
SET search_path = public;
UPDATE installation_limit SET paused_all=true;
ALTER TABLE work_unit ADD COLUMN source_proposal_index integer;
UPDATE work_unit SET source_kind='conversation', source_plan_id=NULL, plan_entry=NULL,
  source_message_id=(SELECT id FROM message WHERE author_kind='engineer'),
  source_proposal_index=CASE WHEN queue_column='ready' THEN 0 ELSE 1 END;
INSERT INTO message(project_id,thread_kind,author_kind,asked,body,state,detail,proposals,cancel_requested)
SELECT id,'project','engineer','discussion','Batch '||i,'answered','','[]',false
FROM project CROSS JOIN generate_series(1,8) i;
INSERT INTO work_unit(project_id,title,description,acceptance,queue_column,position,revision,
  source_kind,requested_by_human_id,source_message_id,source_proposal_index)
SELECT m.project_id,'Duplicate','Outcome '||i,'make test','backlog',
  row_number() OVER (ORDER BY m.body,i)-1,0,'conversation',h.id,m.id,i
FROM message m CROSS JOIN human h CROSS JOIN generate_series(0,4) i WHERE m.body LIKE 'Batch %';
INSERT INTO work_unit_dependency(project_id,unit_id,prerequisite_id,kind)
SELECT u.project_id,u.id,p.id,'human-approval' FROM work_unit u JOIN work_unit p
ON u.position=p.position+1 WHERE u.queue_column='backlog' AND p.queue_column='backlog';
INSERT INTO notice_read(notice_id,human_id) SELECT n.id,h.id FROM notice n CROSS JOIN human h
WHERE NOT EXISTS (SELECT FROM notice_read r WHERE r.notice_id=n.id AND r.human_id=h.id);
-- Supply the post-R4 relations reached by the exporter. One cross-project
-- briefing owns a call that is not linked to a run or a message.
CREATE TABLE briefing(id uuid PRIMARY KEY,project_id uuid,invocation_id uuid);
CREATE TABLE briefing_cover(id uuid DEFAULT gen_random_uuid(),project_id uuid,briefing_id uuid);
CREATE TABLE checkpoint(LIKE briefing_cover INCLUDING ALL);
CREATE TABLE project_event(id uuid,project_id uuid);
CREATE TABLE delivery(id uuid,project_id uuid);
CREATE TABLE review_mark(id uuid,project_id uuid);
CREATE TABLE review_comment(id uuid,project_id uuid);
WITH moved AS (UPDATE invocation SET message_id=NULL WHERE message_id IS NOT NULL RETURNING id)
INSERT INTO briefing SELECT gen_random_uuid(),NULL,id FROM moved;
INSERT INTO briefing_cover(project_id,briefing_id) SELECT p.id,b.id FROM project p CROSS JOIN briefing b;
INSERT INTO checkpoint(project_id,briefing_id) SELECT project_id,briefing_id FROM briefing_cover;
