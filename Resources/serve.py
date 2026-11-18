import sys,os,threading,time
from http.server import ThreadingHTTPServer,SimpleHTTPRequestHandler
from pathlib import Path
root=Path(sys.argv[1]).resolve()
class Handler(SimpleHTTPRequestHandler):
    def translate_path(self,path):
        from urllib.parse import unquote,urlparse
        rel=unquote(urlparse(path).path).removeprefix('/convert/').lstrip('/')
        p=(root/rel).resolve()
        if not p.is_relative_to(root):return str(root/'_missing_')
        return str(p)
    def end_headers(self):
        self.send_header('Cross-Origin-Opener-Policy','same-origin');self.send_header('Cross-Origin-Embedder-Policy','require-corp');super().end_headers()
    def log_message(self,*a):pass
parent=os.getppid()
def watch():
    while os.getppid()==parent:time.sleep(2)
    os._exit(0)
threading.Thread(target=watch,daemon=True).start()
s=ThreadingHTTPServer(('127.0.0.1',0),Handler);print(s.server_port,flush=True);s.serve_forever()
