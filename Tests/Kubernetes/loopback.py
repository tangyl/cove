from http.server import BaseHTTPRequestHandler,HTTPServer
import os,ssl,threading,json,subprocess,sys
from pathlib import Path
class Mock(BaseHTTPRequestHandler):
 def log_message(self,*args):pass
 def do_GET(self):
  if self.headers.get('Authorization')!='Bearer MOCK_KUBE_TOKEN':
   self.send_error(401);return
  route=self.path.split('?')[0]
  routes={'/api':dict(kind='APIVersions',versions=['v1']),'/apis':dict(kind='APIGroupList',groups=[]),'/api/v1':dict(kind='APIResourceList',groupVersion='v1',resources=[dict(name='pods',namespaced=True,kind='Pod',verbs=['get','list'])]),'/api/v1/namespaces/team/pods':dict(kind='PodList',items=[dict(apiVersion='v1',kind='Pod',metadata=dict(name='mock-pod',namespace='team'))])}
  if route not in routes:self.send_error(404);return
  payload=json.dumps(dict(apiVersion='v1',**routes[route])).encode()
  self.send_response(200);self.send_header('Content-Type','application/json');self.send_header('Content-Length',len(payload));self.end_headers();self.wfile.write(payload)
t=str(Path(sys.argv[1]).parent)
# Test-only localhost certificate in the isolated test runner directory.
Path(t+'/local.cnf').write_text("[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=local\n[dn]\nCN=localhost\n[local]\nsubjectAltName=IP:127.0.0.1\nbasicConstraints=critical,CA:true\n")
subprocess.run(['openssl','req','-x509','-newkey','rsa:2048','-nodes','-keyout',t+'/test.key','-out',t+'/test.crt','-days','2','-config',t+'/local.cnf'],check=True,stderr=subprocess.DEVNULL)
ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);ctx.load_cert_chain(t+'/test.crt',t+'/test.key')
s=HTTPServer(('127.0.0.1',0),Mock);s.socket=ctx.wrap_socket(s.socket,server_side=True)
threading.Thread(target=s.serve_forever,daemon=True).start()
os.environ.update(KUBE_TEST_PORT=str(s.server_port),KUBE_TEST_CA=t+'/test.crt')
p=subprocess.run(sys.argv[1:],timeout=100)
s.shutdown()
exit(p.returncode)
