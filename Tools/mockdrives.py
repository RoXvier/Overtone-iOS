#!/usr/bin/env python3
"""Stands in for the cloud drives during the automated checks: same addresses, answers, paging, expiring keys, redirects and encryption.
usage: mockdrives.py <music-dir> <port>   requests arrive as http://127.0.0.1:<port>/<real host>/<real path>"""
import sys,os,json,base64,hashlib,threading,time,re
from http.server import ThreadingHTTPServer,BaseHTTPRequestHandler
from urllib.parse import urlsplit,parse_qsl,unquote,quote
from pathlib import Path
from Crypto.Cipher import AES
from Crypto.Util import Counter
from Crypto.PublicKey import RSA
ROOT=Path(sys.argv[1]); PORT=int(sys.argv[2]); LOG=[]
b64=lambda b:base64.urlsafe_b64encode(b).decode().rstrip('='); un=lambda s:base64.urlsafe_b64decode(s+'='*(-len(s)%4))
nodes={}  # id -> dict(name,parent,path,dir,size)
def walk(p,parent):
    i='n%05d'%len(nodes); nodes[i]=dict(id=i,name=p.name,parent=parent,path=p,dir=p.is_dir(),size=0 if p.is_dir() else p.stat().st_size)
    if p.is_dir():
        for c in sorted(p.iterdir()): walk(c,i)
    return i
root=walk(ROOT,None); nodes[root]['name']='root'
kids=lambda i:[n for n in nodes.values() if n['parent']==i]
def rel(n): return '' if n['parent'] is None else rel(nodes[n['parent']])+'/'+n['name']
bypath={rel(n).lower():n for n in nodes.values()}
# keys: every access key is good for a limited number of calls, so renewal is exercised too
keys={}; refreshes={'google':'R-google-1','dropbox':'R-dropbox-1','microsoft':'R-microsoft-1','baidu':'R-baidu-1'}; state=dict(renewals=0,pending=2,busy=1,megabusy=1,cash=1,verifier={})
def grant(who):
    k=f'A-{who}-{len(keys)+1}'; keys[k]=dict(who=who,left=9); return k
# ---- MEGA account
master=os.urandom(16); PASS='correct-horse'; SALT=os.urandom(16); dk=hashlib.pbkdf2_hmac('sha512',PASS.encode(),SALT,100000,32); RSAK=RSA.generate(2048,e=17) if False else RSA.generate(2048); SID=os.urandom(43)
def mpi(n): b=n.to_bytes((n.bit_length()+7)//8,'big'); return n.bit_length().to_bytes(2,'big')+b
ecb=lambda k,d:AES.new(k,AES.MODE_ECB).encrypt(d)
priv=b''.join(mpi(x) for x in (RSAK.p,RSAK.q,RSAK.d,RSAK.u)); priv+=os.urandom(-len(priv)%16)
m=int.from_bytes(SID+os.urandom(200),'big'); m%=RSAK.n
while len(m.to_bytes(256,'big').lstrip(b'\0'))!=243: SID=bytes([SID[0]|1])+SID[1:]; m=int.from_bytes(SID+os.urandom(200),'big')
csid=mpi(pow(m,RSAK.e,RSAK.n)); share=os.urandom(16); mfa={'on':False}
fk={i:os.urandom(16 if n['dir'] else 32) for i,n in nodes.items()}
def attr(n):
    k=fk[n['id']]; k=k if n['dir'] else bytes(a^b for a,b in zip(k[:16],k[16:])); d=b'MEGA'+json.dumps({'n':n['name']},ensure_ascii=False).encode(); d+=b'\0'*(-len(d)%16); return b64(AES.new(k,AES.MODE_CBC,b'\0'*16).encrypt(d))
def meganode(n,wrap,owner,top):
    t=1 if n['dir'] else 0; e=dict(h=n['id'],p=n['parent'] if n['parent']!=root or top is None else top,u='USERHANDLE1',t=t,a=attr(n),k=f"{owner}:{b64(ecb(wrap,fk[n['id']]))}",ts=1); 
    if not n['dir']: e['s']=n['size']
    return e
class H(BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    def log_message(self,*a): pass
    def out(self,code,body=b'',head={}):
        if not isinstance(body,bytes): body=json.dumps(body,ensure_ascii=False).encode(); head={'Content-Type':'application/json',**head}
        self.send_response(code)
        for k,v in head.items(): self.send_header(k,v)
        self.send_header('Content-Length',str(len(body))); self.end_headers(); self.wfile.write(body)
    def file(self,n,data=None):
        d=data if data is not None else n['path'].read_bytes(); r=self.headers.get('Range'); LOG.append(('range',r))
        if r and (m:=re.match(r'bytes=(\d+)-(\d*)$',r)):
            a=int(m[1]); b=min(int(m[2]) if m[2] else len(d)-1,len(d)-1); return self.out(206,d[a:b+1],{'Content-Range':f'bytes {a}-{b}/{len(d)}','Content-Type':'application/octet-stream'})
        self.out(200,d,{'Content-Type':'application/octet-stream'})
    def auth(self,who,key=None):
        k=key or (self.headers.get('Authorization') or '').removeprefix('Bearer '); r=keys.get(k)
        if not r or r['who']!=who or r['left']<=0: return False
        r['left']-=1; return True
    def do_POST(self): self.handle_all()
    def do_GET(self): self.handle_all()
    def do_PROPFIND(self): self.handle_all()
    def handle_all(self):
        n=int(self.headers.get('Content-Length') or 0); body=self.rfile.read(n); u=urlsplit(self.path); _,host,path=(u.path+'/').split('/',2); path='/'+path.rstrip('/'); q=dict(parse_qsl(u.query,keep_blank_values=True))
        try: self.route(host,path,q,body)
        except BrokenPipeError: pass
        except Exception as e: import traceback; traceback.print_exc(); self.out(500,{'mock':str(e)})
    def route(self,host,path,q,body):
        form=dict(parse_qsl(body.decode(errors='replace'))) if b'grant_type' in body else {}
        if host=='mock' and path=='/cut': return self.out(200,{'r':os.system(os.environ.get('CUT','true'))})
        if host=='mock': return self.out(200,dict(state,keys={k:v for k,v in keys.items()},log=len(LOG),cross=state.get('cross',0))) if path=='/state' else self.out(200,(mfa.update(on=q.get('on')=='1'),{})[1]) if path=='/mfa' else self.out(200,([k.update(left=0) for k in keys.values()],{})[1])
        for h,p,who in (('oauth2.googleapis.com','/token','google'),('api.dropboxapi.com','/oauth2/token','dropbox'),('login.microsoftonline.com','/common/oauth2/v2.0/token','microsoft'),('openapi.baidu.com','/oauth/2.0/token','baidu')):
            if host==h and path==p:
                f=form or q; time.sleep(.15)
                if f['grant_type']=='refresh_token':
                    if f['refresh_token']!=refreshes[who]: return self.out(400,{'error':'invalid_grant'})
                    if who=='baidu' and f.get('client_secret')!='baidu-secret': return self.out(400,{'error':'invalid_client'})
                    state['renewals']+=1; r={'access_token':grant(who),'expires_in':3600}
                    if who in('microsoft','baidu'): refreshes[who]=f'R-{who}-{state["renewals"]+1}'; r['refresh_token']=refreshes[who]  # one-time refresh keys
                    return self.out(200,r)
                if f['grant_type']=='device_token':
                    if state['pending']>0: state['pending']-=1; return self.out(400,{'error':'authorization_pending'})
                    return self.out(200,{'access_token':grant(who),'refresh_token':refreshes[who],'expires_in':2592000})
                if f['grant_type']=='authorization_code':
                    want=b64(hashlib.sha256(f['code_verifier'].encode()).digest())
                    if f['code']!='CODE-'+want: return self.out(400,{'error':'invalid_grant'})
                    return self.out(200,{'access_token':grant(who),'refresh_token':refreshes[who],'expires_in':3600})
        if (host,path)==('openapi.baidu.com','/oauth/2.0/device/code'): return self.out(200,{'device_code':'DEV','user_code':'abcd1234','verification_url':'https://openapi.baidu.com/device','interval':5,'expires_in':300})
        if host=='www.googleapis.com':
            if not self.auth('google'): return self.out(401,{'error':{'code':401}})
            if state['busy']>0: state['busy']-=1; return self.out(503,{},{'Retry-After':'1'})
            if path=='/drive/v3/files':
                m=re.match(r"'(\w+)' in parents and trashed=false",q['q']); l=kids(root if m[1]=='root' else m[1]) if m else []
                if not m: assert q['q']=='sharedWithMe=true and trashed=false'; l=[n for n in nodes.values() if n['name']=='gbk.mp3']
                at=int(q.get('pageToken','0')); page=l[at:at+3]; r={'files':[{'id':n['id'],'name':n['name'],'mimeType':'application/vnd.google-apps.folder' if n['dir'] else 'audio/x','size':str(n['size'])} if i%2 or n['dir'] is False else {'id':'short'+n['id'],'name':n['name'],'mimeType':'application/vnd.google-apps.shortcut','shortcutDetails':{'targetId':n['id'],'targetMimeType':'application/vnd.google-apps.folder'}} for i,n in enumerate(page)]}
                if at+3<len(l): r['nextPageToken']=str(at+3)
                return self.out(200,r)
            i=path.split('/')[-1]; assert q['alt']=='media'; return self.file(nodes[i]) if i in nodes else self.out(404,{})
        if host=='api.dropboxapi.com':
            if not self.auth('dropbox'): return self.out(401,{'error_summary':'expired_access_token/'})
            j=json.loads(body); full=lambda n:({'.tag':'folder','name':n['name'],'path_lower':rel(n).lower(),'id':'id:'+n['id']} if n['dir'] else {'.tag':'file','name':n['name'],'path_lower':rel(n).lower(),'id':'id:'+n['id'],'size':n['size']})
            if path.endswith('/continue'): p,at=j['cursor'].rsplit('|',1); at=int(at)
            else: p,at=j['path'],0
            if p not in bypath: return self.out(409,{'error_summary':'path/not_found/'})
            l=kids(bypath[p]['id']); return self.out(200,{'entries':[full(n) for n in l[at:at+2]],'cursor':f'{p}|{at+2}','has_more':at+2<len(l)})
        if host=='content.dropboxapi.com':
            if not self.auth('dropbox'): return self.out(401,{})
            return self.file(nodes[json.loads(self.headers['Dropbox-API-Arg'])['path'].removeprefix('id:')])
        if host=='graph.microsoft.com':
            if not self.auth('microsoft'): return self.out(401,{})
            p=path.split('/v1.0/')[1]
            if p.endswith('/content'): i=p.split('/')[-2]; return self.out(302,b'',{'Location':f'http://127.0.0.1:{PORT}/public.dm.files.1drv.com/y4m/{i}?tempauth=1'}) if False else self.out(302,b'',{'Location':f'http://localhost:{PORT}/public.dm.files.1drv.com/y4m/{i}?tempauth=1'})
            i=root if 'root/children' in p else p.split('/')[-2]; l=kids(i); at=int(q.get('$skiptoken','0')); r={'value':[]}
            for k,n in enumerate(l[at:at+2]):
                e={'id':n['id'],'name':n['name'],'size':n['size'],'parentReference':{'driveId':'b!DRIVE'}}; e['folder' if n['dir'] else 'file']={}
                if n['name']=='Orrery': e={'id':'link','name':n['name'],'remoteItem':{**e}}
                r['value'].append(e)
            if at+2<len(l): r['@odata.nextLink']=f'https://graph.microsoft.com/v1.0/{p}?$select=id&$skiptoken={at+2}'
            return self.out(200,r)
        if host in('public.dm.files.1drv.com','d.pcs.baidu.com','allall01.baidupcs.com'):
            if self.headers.get('Authorization'): state['cross']=state.get('cross',0)+1; return self.out(401,b'key leaked to another host')
            if 'baidu' in host and self.headers.get('User-Agent')!='pan.baidu.com': return self.out(403,b'')
            if host=='d.pcs.baidu.com': return self.out(302,b'',{'Location':f'http://localhost:{PORT}/allall01.baidupcs.com{path}'}) if self.auth('baidu',q.get('access_token')) else self.out(401,b'')
            return self.file(nodes[path.split('/')[-1]])
        if host=='pan.baidu.com':
            if not self.auth('baidu',q.get('access_token')): return self.out(200,{'errno':-6})
            if self.headers.get('User-Agent')!='pan.baidu.com': return self.out(403,{})
            fs=lambda n:int(n['id'][1:])+900719925474
            if path.endswith('/file'):
                p='' if q['dir']=='/' else q['dir']; n=next((x for x in nodes.values() if rel(x)==p),None)
                if not n: return self.out(200,{'errno':-9})
                return self.out(200,{'errno':0,'list':[{'fs_id':fs(x),'server_filename':x['name'],'path':rel(x),'isdir':int(x['dir']),'size':x['size']} for x in kids(n['id'])]})
            i=json.loads(q['fsids'])[0]; n=next(x for x in nodes.values() if fs(x)==i); return self.out(200,{'errno':0,'list':[{'dlink':f"http://127.0.0.1:{PORT}/d.pcs.baidu.com/file/{n['id']}?fid=1"}]})
        if host=='g.api.mega.co.nz':
            c=json.loads(body)[0]; a=c['a']
            if state['megabusy']>0: state['megabusy']-=1; return self.out(200,-3)
            if a=='us0': return self.out(200,[{'v':2,'s':b64(SALT)}])
            if a=='us':
                if state['cash']>0 and not self.headers.get('X-Hashcash'): self.token=b64(os.urandom(48)); H.tok=self.token; return self.out(402,b'',{'X-Hashcash':f'1:192:1700000000:{self.token}'})
                if self.headers.get('X-Hashcash'):
                    v,t,p=self.headers['X-Hashcash'].split(':'); ok=t==H.tok and int.from_bytes(hashlib.sha256(un(p)+un(t)*262144).digest()[:4],'big')<=(((192&63)<<1)+1)<<((192>>6)*7+3); state['cash']=0 if ok else 1
                    if not ok: return self.out(402,b'',{'X-Hashcash':f'1:192:1700000000:{H.tok}'})
                if c['user']!='me@example.com' or un(c['uh'])!=dk[16:]: return self.out(200,-9)
                if mfa['on'] and 'mfa' not in c: return self.out(200,-26)
                if mfa['on'] and c['mfa']!='123456': return self.out(200,-5)
                return self.out(200,[{'k':b64(ecb(dk[:16],master)),'privk':b64(ecb(master,priv)),'csid':b64(csid),'u':'USERHANDLE1'}])
            link=q.get('n'); 
            if not link and q.get('sid')!=b64(SID): return self.out(200,-15)
            if a=='f':
                l=[n for n in nodes.values() if n['id']!=root]
                if link: 
                    top=dict(h='TOPNODE1',p='elsewhere',u='USERHANDLE1',t=1,a='',k=''); fk['TOPNODE1']=os.urandom(16); top['a']=attr(dict(id='TOPNODE1',name='公开分享',dir=True)); top['k']=f"TOPNODE1:{b64(ecb(share,fk['TOPNODE1']))}"
                    return self.out(200,[{'f':[top]+[meganode(n,share,'TOPNODE1','TOPNODE1') for n in l]}])
                inc=dict(h='INCOMING',p='SOMEWHERE',u='FRIEND00001',su='FRIEND00001',sk=b64(ecb(master,share)),t=1,k='',a=''); fk['INCOMING']=os.urandom(16); inc['a']=attr(dict(id='INCOMING',name='朋友的歌',dir=True)); inc['k']=f"FRIEND00001:{b64(ecb(master,fk['INCOMING']))}/INCOMING:{b64(ecb(share,fk['INCOMING']))}"
                    
                return self.out(200,[{'f':[dict(h='ROOTNODE',p='',u='USERHANDLE1',t=2,a='',k=''),dict(h='TRASH000',p='',t=4,a='',k='')]+[meganode(n,master,'USERHANDLE1','ROOTNODE') for n in l]+[inc],'ok':[]}])
            if a=='g': n=nodes[c['n']]; return self.out(200,[{'g':f"http://gfs1.userstorage.mega.co.nz/dl/{n['id']}",'s':n['size'],'at':attr(n)}])
        if host=='gfs1.userstorage.mega.co.nz':
            _,_,i,r=path.split('/'); a,b=map(int,r.split('-')); n=nodes[i]; k=fk[i]; d=AES.new(bytes(x^y for x,y in zip(k[:16],k[16:])),AES.MODE_CTR,counter=Counter.new(64,prefix=k[16:24],initial_value=0)).encrypt(n['path'].read_bytes()); return self.out(200,d[a:b+1])
        if host in('dav.example.com','openlist.example.com'):  # one answers with full addresses, the other with bare paths; both encode names
            if self.headers.get('Authorization')!='Basic '+base64.b64encode('me:pä:ss'.encode()).decode(): return self.out(401,b'')
            pre='/remote.php/dav/files/me' if host=='dav.example.com' else '/dav'; p=unquote(path[len(pre):]); n=bypath.get(p.lower())
            if not path.startswith(pre) or not n: return self.out(404,b'')
            if self.command!='PROPFIND': return self.file(n) if host=='dav.example.com' else self.out(302,b'',{'Location':f'http://localhost:{PORT}/public.dm.files.1drv.com/raw/{n["id"]}'})
            ns='d' if host=='dav.example.com' else 'D'; x=f'<?xml version="1.0"?><{ns}:multistatus xmlns:{ns}="DAV:">'
            for c in [n]+(kids(n['id']) if n['dir'] else []):
                h=quote(pre+rel(c)+('/' if c['dir'] else '')); h=('http://dav.example.com' if ns=='d' and c['dir'] else '')+h
                x+=f'<{ns}:response><{ns}:href>{h}</{ns}:href><{ns}:propstat><{ns}:prop><{ns}:displayname>{c["name"].replace("&","&amp;")}</{ns}:displayname><{ns}:resourcetype>{f"<{ns}:collection/>" if c["dir"] else ""}</{ns}:resourcetype>'+('' if c['dir'] else f'<{ns}:getcontentlength>{c["size"]}</{ns}:getcontentlength>')+f'</{ns}:prop><{ns}:status>HTTP/1.1 200 OK</{ns}:status></{ns}:propstat></{ns}:response>'
            return self.out(207,(x+f'</{ns}:multistatus>').encode(),{'Content-Type':'application/xml'})
        if host=='music.example.com':
            ok=lambda r:self.out(200,{'subsonic-response':{'status':'ok','version':'1.16.1',**r}})
            w=('sub sonic'+q.get('s','')).encode()
            if q.get('t') not in (hashlib.md5(w).hexdigest(),*([hashlib.sha256(w).hexdigest()[:32]] if os.environ.get('NO_MD5') else [])) or q['u']!='me': return self.out(200,{'subsonic-response':{'status':'failed','error':{'code':40,'message':'Wrong username or password'}}})
            m=path.split('/rest/')[1].removesuffix('.view'); al=[n for n in nodes.values() if n['dir'] and any(not k['dir'] and k['name'].endswith(('.flac','.mp3','.opus')) for k in kids(n['id'])) and n['id']!=root]
            if m=='ping': return ok({})
            if m=='getAlbumList2': at=int(q['offset']); return ok({'albumList2':{'album':[{'id':n['id'],'name':n['name'],'artist':nodes[n['parent']]['name'],'year':2024,'coverArt':n['id']} for n in al[at:at+int(q['size'])]]}})
            if m=='getArtists': return ok({'artists':{'index':[{'name':'#','artist':[{'id':'a1','name':'雾港三重奏','albumCount':2}]}]}})
            if m=='getArtist': return ok({'artist':{'album':[{'id':n['id'],'name':n['name']} for n in al if nodes[n['parent']]['name']=='雾港三重奏']}})
            if m=='getAlbum': n=nodes[q['id']]; return ok({'album':{'id':n['id'],'name':n['name'],'artist':'雾港三重奏','song':[{'id':k['id'],'title':k['name'][3:-5],'artist':'雾港三重奏','album':n['name'],'track':int(k['name'][:2]),'duration':10,'bitRate':900,'size':k['size'],'suffix':k['name'].rsplit('.',1)[1],'samplingRate':44100,'bitDepth':16,'coverArt':n['id']} for k in kids(n['id']) if k['name'][:2].isdigit() and not k['name'].endswith('.lrc')]}})
            if m=='stream': assert q['format']=='raw'; return self.file(nodes[q['id']])
        if host=='jelly.example.com':
            path=path.removeprefix('/base'); tok=re.search(r'Token="([^"]*)"',self.headers.get('Authorization') or ''); al=[n for n in nodes.values() if n['dir'] and any(not k['dir'] and k['name'].endswith(('.flac','.mp3','.opus')) for k in kids(n['id'])) and n['id']!=root]
            if path=='/Users/AuthenticateByName':
                b=json.loads(body); assert 'DeviceId=' in self.headers['Authorization']
                if b['Username']!='me' or b['Pw']!='jelly pw': return self.out(401,b'')
                return self.out(200,{'AccessToken':grant('jelly'),'User':{'Id':'u1','Name':'me'}})
            if not tok or not self.auth('jelly',tok[1]): return self.out(401,b'')
            page=lambda l:self.out(200,{'Items':l[int(q.get('startIndex',0)):][:min(3,int(q.get('limit',99)))] if False else l[int(q.get('startIndex',0)):][:int(q.get('limit',99))],'TotalRecordCount':len(l)})
            alb=lambda n:{'Id':n['id'],'Name':n['name'],'Type':'MusicAlbum','AlbumArtist':nodes[n['parent']]['name'],'ProductionYear':2024}
            song=lambda k,n:{'Id':k['id'],'Name':k['name'][3:].rsplit('.',1)[0],'Type':'Audio','Artists':['雾港三重奏'],'Album':n['name'],'AlbumId':n['id'],'AlbumPrimaryImageTag':'x','AlbumArtist':'雾港三重奏','IndexNumber':int(k['name'][:2]),'ParentIndexNumber':1,'RunTimeTicks':100000000,'NormalizationGain':-3.5,'MediaSources':[{'Container':k['name'].rsplit('.',1)[1],'Size':k['size'],'Bitrate':900000,'MediaStreams':[{'Type':'EmbeddedImage','Codec':'mjpeg'},{'Type':'Audio','Codec':'flac','SampleRate':44100,'BitDepth':16,'Channels':2}]}]}
            songs=lambda n:[song(k,n) for k in kids(n['id']) if k['name'][:2].isdigit() and not k['name'].endswith('.lrc')]
            if path=='/Items' and q.get('includeItemTypes')=='MusicAlbum': return page([alb(n) for n in al if q.get('albumArtistIds','')in('','a1' if nodes[n['parent']]['name']=='雾港三重奏' else '')])
            if path=='/Items' and q.get('includeItemTypes')=='Playlist': return page([{'Id':'p1','Name':'夜里','Type':'Playlist'}])
            if path=='/Items' and 'parentId' in q: return page(songs(nodes[q['parentId']]))
            if path=='/Artists/AlbumArtists': return page([{'Id':'a1','Name':'雾港三重奏','Type':'MusicArtist'}])
            if path=='/Playlists/p1/Items': n=next(n for n in al if n['name']=='板面图形'); return page([dict(s,PlaylistItemId='z') for s in songs(n)[::-1]])
            m=re.match(r'/Audio/(n\d+)/stream$',path)
            if m and q.get('static')=='true': return self.file(nodes[m[1]])
        print('unknown',host,path); self.out(404,{})
print('PASSWORD',PASS); print('SHARE',b64(share),flush=True)
ThreadingHTTPServer(('0.0.0.0',PORT),H).serve_forever()
