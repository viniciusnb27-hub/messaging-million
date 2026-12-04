#!/usr/bin/env python3
"""Isolated SQL plan reproduction (Python standard library + PostgreSQL 14+).

Example, from the project root:
  python reports/query_plan_fixture.py --postgres-bin /path/to/postgresql/bin \
      --output reports/query-plan-reproduction.json

Needs space for one million synthetic messages, one million outbox entries and
indexes/WAL. No application or WhatsApp traffic runs. The database directory is
new and temporary; --keep-data preserves it for inspection. Existing databases
and user data are never opened. SQL timings exclude end-to-end pipeline costs.
"""
import socket,struct,subprocess,time,json,pathlib,shutil,signal,argparse,tempfile
parser=argparse.ArgumentParser(description='Run isolated PostgreSQL query plans with one million synthetic messages; never connects to an existing database.')
parser.add_argument('--postgres-bin',required=True,type=pathlib.Path,help='Directory containing PostgreSQL initdb and postgres binaries')
parser.add_argument('--project-root',type=pathlib.Path,default=pathlib.Path(__file__).resolve().parents[1])
parser.add_argument('--output',type=pathlib.Path,default=pathlib.Path('query-plan-reproduction.json'))
parser.add_argument('--keep-data',action='store_true',help='Keep the newly generated temporary database for inspection')
args=parser.parse_args()
ROOT=pathlib.Path(tempfile.mkdtemp(prefix='messaging-million-query-plans-'))
BIN=args.postgres_bin.resolve()
print(json.dumps({'isolatedTemporaryDatabase':str(ROOT),'output':str(args.output)}),flush=True)
class PG:
 def __init__(self,port):
  self.s=socket.create_connection(('127.0.0.1',port),timeout=10)
  self.s.settimeout(180)
  p=struct.pack('!I',196608)+b'user\0postgres\0database\0postgres\0\0'
  self.s.sendall(struct.pack('!I',len(p)+4)+p);self.read()
 def exact(self,n):
  data=b''
  while len(data)<n:
   part=self.s.recv(n-len(data))
   if not part: raise RuntimeError('Postgres closed connection')
   data+=part
  return data
 def read(self):
  rows=[];error=None
  while True:
   typ=self.exact(1);n=struct.unpack('!I',self.exact(4))[0];data=self.exact(n-4)
   if typ==b'D':
    count=struct.unpack('!H',data[:2])[0];p=2;row=[]
    for _ in range(count):
     length=struct.unpack('!i',data[p:p+4])[0];p+=4
     row.append(None if length<0 else data[p:p+length].decode())
     if length>=0:p+=length
    rows.append(row)
   elif typ==b'E':error=data.decode(errors='replace').replace('\0','|')
   elif typ==b'R' and struct.unpack('!I',data[:4])[0]!=0:raise RuntimeError('Unexpected auth')
   elif typ==b'Z':
    if error:raise RuntimeError(error)
    return rows
 def query(self,sql):
  p=sql.encode()+b'\0';self.s.sendall(b'Q'+struct.pack('!I',len(p)+4)+p);return self.read()
 def explain(self,sql):
  self.query('BEGIN');
  try:return json.loads(self.query('EXPLAIN (ANALYZE,BUFFERS,FORMAT JSON) '+sql)[0][0])[0]
  finally:self.query('ROLLBACK')

def walk(p):
 yield {k:p.get(k) for k in ('Node Type','Relation Name','Index Name','Actual Rows','Actual Total Time','Plan Rows','Rows Removed by Filter','Sort Method','Shared Hit Blocks','Shared Read Blocks','Index Cond') if k in p}
 for x in p.get('Plans',[]):yield from walk(x)

DATA=ROOT/'data'
if not (DATA/'PG_VERSION').exists():
 with (ROOT/'initdb.log').open('w') as out:
  subprocess.run([str(BIN/'initdb'),'-D',str(DATA),'-A','trust','-U','postgres','--no-locale','-E','UTF8'],stdout=out,stderr=subprocess.STDOUT,check=True)
s=socket.socket();s.bind(('127.0.0.1',0));port=s.getsockname()[1];s.close()
log=(ROOT/'postgres.log').open('a')
process=subprocess.Popen([str(BIN/'postgres'),'-D',str(DATA),'-h','127.0.0.1','-p',str(port),'-c','unix_socket_directories='],stdout=log,stderr=subprocess.STDOUT)
try:
 for i in range(600):
  try:pg=PG(port);break
  except (ConnectionRefusedError,TimeoutError,RuntimeError):time.sleep(.05)
 else:raise RuntimeError('PG not ready: '+(ROOT/'postgres.log').read_text())
 if pg.query("SELECT to_regclass('messages')")[0][0] is None:
  pg.query((args.project_root/'src/main/resources/db/migration/V1__messaging_schema.sql').read_text())
  started=time.monotonic()
  pg.query("""INSERT INTO messages(id,campaign_id,recipient,template_json,consent_reference,expires_at,next_attempt_at)
SELECT md5('message-'||g)::uuid,'million-backlog','synthetic-'||g,'{}'::jsonb,'synthetic-consent',now()+interval '7 days',now() FROM generate_series(1,1000000) g;
INSERT INTO message_outbox(id,message_id,attempt_number,available_at,created_at)
SELECT md5('outbox-'||g)::uuid,md5('message-'||g)::uuid,1,now(),now() FROM generate_series(1,1000000) g;
ANALYZE messages;ANALYZE message_outbox;""")
  print(json.dumps({'load_1m_seconds':time.monotonic()-started}),flush=True)
 queries={
 'old_claim':"""SELECT o.id,o.message_id FROM message_outbox o JOIN messages m ON m.id=o.message_id
WHERE ((o.status='PENDING' AND o.available_at<=clock_timestamp()) OR (o.status='IN_FLIGHT' AND o.lease_until<=clock_timestamp()))
AND m.status IN ('PENDING','RETRY') AND m.expires_at>clock_timestamp() AND m.next_attempt_at<=clock_timestamp()
AND o.attempt_number=m.attempt_count+1 ORDER BY o.available_at,o.created_at,o.id LIMIT 500 FOR UPDATE OF o SKIP LOCKED""",
 'split_pending_join':"""SELECT o.id,o.message_id FROM message_outbox o JOIN messages m ON m.id=o.message_id
WHERE o.status='PENDING' AND o.available_at<=statement_timestamp()
AND m.status IN ('PENDING','RETRY') AND m.expires_at>statement_timestamp() AND m.next_attempt_at<=statement_timestamp()
AND o.attempt_number=m.attempt_count+1 ORDER BY o.available_at,o.created_at,o.id LIMIT 500 FOR UPDATE OF o SKIP LOCKED""",
 'split_pending_bounded':"""WITH candidates AS MATERIALIZED (SELECT id,message_id,attempt_number FROM message_outbox
WHERE status='PENDING' AND available_at<=statement_timestamp() ORDER BY available_at,created_at,id LIMIT 500 FOR UPDATE SKIP LOCKED)
SELECT o.id,o.message_id FROM candidates o JOIN messages m ON m.id=o.message_id
WHERE m.status IN ('PENDING','RETRY') AND m.expires_at>statement_timestamp() AND m.next_attempt_at<=statement_timestamp()
AND o.attempt_number=m.attempt_count+1""",
 'old_recover_expired':"""UPDATE messages SET status='EXPIRED',next_attempt_at=NULL,last_error_code='MESSAGE_EXPIRED',updated_at=clock_timestamp()
WHERE status IN ('PENDING','RETRY') AND expires_at<=clock_timestamp()""",
 'new_recover_expired':"""UPDATE messages SET status='EXPIRED',next_attempt_at=NULL,last_error_code='MESSAGE_EXPIRED',updated_at=clock_timestamp()
WHERE status IN ('PENDING','RETRY') AND expires_at<=statement_timestamp()""",
 'old_stats':"SELECT status,count(*) FROM messages WHERE campaign_id='million-backlog' GROUP BY status",
 }

 queries['split_pending_correlated_500']="""SELECT o.id,o.message_id FROM message_outbox o
WHERE o.status='PENDING' AND o.available_at<=statement_timestamp()
AND (SELECT m.status IN ('PENDING','RETRY') AND m.expires_at>statement_timestamp()
     AND m.next_attempt_at<=statement_timestamp() AND o.attempt_number=m.attempt_count+1
     FROM messages m WHERE m.id=o.message_id)
ORDER BY o.available_at,o.created_at,o.id LIMIT 500 FOR UPDATE OF o SKIP LOCKED"""
 queries['split_pending_lateral_500']="""SELECT o.id,o.message_id FROM message_outbox o
JOIN LATERAL (SELECT m.id FROM messages m WHERE m.id=o.message_id
AND m.status IN ('PENDING','RETRY') AND m.expires_at>statement_timestamp() AND m.next_attempt_at<=statement_timestamp()
AND o.attempt_number=m.attempt_count+1 OFFSET 0) m ON true
WHERE o.status='PENDING' AND o.available_at<=statement_timestamp()
ORDER BY o.available_at,o.created_at,o.id LIMIT 500 FOR UPDATE OF o SKIP LOCKED"""
 for key in ['old_claim','split_pending_join','split_pending_correlated_500','split_pending_lateral_500']:
  queries[key.replace('_500','')+'_100']=queries[key].replace('LIMIT 500','LIMIT 100')
 queries={k:v for k,v in queries.items() if k in ('old_claim','old_claim_100','split_pending_correlated_500','split_pending_correlated_100','old_recover_expired','new_recover_expired','old_stats')}
 queries['expired_correlated_100']=queries['split_pending_correlated_100'].replace("o.status='PENDING' AND o.available_at<=statement_timestamp()", "o.status='IN_FLIGHT' AND o.lease_until<=statement_timestamp()").replace('ORDER BY o.available_at,o.created_at,o.id','ORDER BY o.lease_until,o.id')
 pg.query("""UPDATE messages SET status='PENDING',attempt_count=0,next_attempt_at=now(),provider_id=NULL WHERE status='DELIVERED';
UPDATE message_outbox SET status='PENDING',published_at=NULL WHERE status='PUBLISHED';ANALYZE messages;ANALYZE message_outbox;""")
 plans={}
 for scenario in ['all_pending','mixed_delivery','stale_outbox_prefix_1000']:
  if scenario=='stale_outbox_prefix_1000':
   pg.query("""UPDATE messages SET status='PENDING',attempt_count=0,next_attempt_at=now(),provider_id=NULL WHERE status='DELIVERED';
UPDATE message_outbox SET status='PENDING',published_at=NULL WHERE status='PUBLISHED';ANALYZE messages;ANALYZE message_outbox;""")
   pg.query("""UPDATE messages m SET status='DELIVERED',attempt_count=1,next_attempt_at=NULL,provider_id='mock:'||m.id
WHERE m.id IN (SELECT message_id FROM message_outbox ORDER BY available_at,created_at,id LIMIT 1000);ANALYZE messages;""")
  if scenario=='mixed_delivery':
   pg.query("""UPDATE messages m SET status='DELIVERED',attempt_count=1,next_attempt_at=NULL,provider_id='mock:'||m.id
WHERE m.id IN (SELECT md5('message-'||g)::uuid FROM generate_series(1,439617) g);
UPDATE message_outbox o SET status='PUBLISHED',published_at=now()
WHERE o.message_id IN (SELECT md5('message-'||g)::uuid FROM generate_series(1,439617) g);
ANALYZE messages; ANALYZE message_outbox;""")
  print(json.dumps({'scenario':scenario,'statuses':pg.query("SELECT status,count(*) FROM messages GROUP BY status")}),flush=True)
  scenario_plans={}
  for name,q in queries.items():
   measurements=[]
   for repeat in range(2):
    plan=pg.explain(q);measurements.append(plan)
   scenario_plans[name]=measurements
   print(json.dumps({'scenario':scenario,'query':name,'execution_ms':[p['Execution Time'] for p in measurements],
      'last_plan':list(walk(measurements[-1]['Plan']))}),flush=True)
  plans[scenario]=scenario_plans
 args.output.parent.mkdir(parents=True,exist_ok=True)
 args.output.write_text(json.dumps({'queries':queries,'scenarios':plans},indent=2))

finally:
 if "pg" in locals():pg.s.close()
 process.send_signal(signal.SIGINT)
 try:process.wait(timeout=30)
 except subprocess.TimeoutExpired:process.kill();process.wait()
 log.close()

 if not args.keep_data:shutil.rmtree(ROOT)
