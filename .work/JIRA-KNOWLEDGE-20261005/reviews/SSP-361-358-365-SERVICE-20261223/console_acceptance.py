"""同 Store 的 CUA 查詢與原工作台整合；限時合成資料。"""
import sys,json
from pathlib import Path
ROOT=Path(__file__).resolve().parents[4]
sys.path.insert(0,str(ROOT/'product/company-knowledge/python'))
import test_service_recovery as recovery
from company_host import CompanyHost
from test_cua_permissions import FakeCuaAuthority
from test_company_host import TOKENIZER
from company_store import CompanyStore
from tokenizers import Tokenizer
h=recovery.ServiceRecoveryTest();h.setUp()
try:
 h.start();store=CompanyStore(h.directory);sources=set()
 for item in store.approved_revisions(scope='DEMO'):
  row=store.get(id=item['id'],scope='DEMO',reviewed_revision=item['revision'])
  sources.update(ref['ref']for ref in row['source_refs'])
  for aspect in row.get('aspects',[]):sources.update(ref['ref']for ref in aspect['source_refs'])
 path=h.root/'cua-ui.json';path.write_text(json.dumps({'identities':{'cua-ui':{'employee_id':'示範同仁','active':True,'groups':['staff']}},'sources':{ref:['staff']for ref in sources}}))
 authority=FakeCuaAuthority(path);principal=authority.authenticate('Bearer cua-ui')
 host=CompanyHost(store,scope='DEMO',tokenizer=Tokenizer.from_file(str(TOKENIZER)),authority=authority)
 query=host.query(principal,{'request_id':'ui-company-query','task_ref':'公司查用整合驗收','query':'通知信'})
 for token,key in [('demo-submitter','ui-rd'),('demo-limited','ui-ops')]:
  status,_=h.request('/api/query',token,{'request_id':key,'scope':'DEMO','task_ref':'控制台組別驗收','query':'通知信'})
  assert status==200
 out=Path(__file__).with_name('console-live.json');out.write_text(json.dumps({'url':'http://127.0.0.1:'+str(h.port),'query_id':query['receipt']['query_id'],'pending':3,'same_store':True},ensure_ascii=False,indent=2))
 print(out.read_text(),flush=True)
 input('驗收後Enter停止測試服務：')
finally:h.doCleanups()
