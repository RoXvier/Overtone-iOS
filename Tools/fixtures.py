#!/usr/bin/env python3
"""Makes the small test library used by the simulator checks. Needs ffmpeg and a folder with one file per format.
usage: fixtures.py <formats-dir> <out-dir>"""
import sys,os,subprocess,wave,shutil,pathlib,zipfile
import numpy as np
F=pathlib.Path(sys.argv[1]); O=pathlib.Path(sys.argv[2]); shutil.rmtree(O,ignore_errors=True); O.mkdir(parents=True); T=pathlib.Path('/tmp/fx'); T.mkdir(exist_ok=True); rng=np.random.default_rng(7)
fs=44100
def music(sec,root,seed):
    r=np.random.default_rng(seed); t=np.arange(int(fs*sec))/fs; out=np.zeros((len(t),2)); beat=60/r.integers(84,124)
    chords=[[0,3,7,10],[5,8,12,15],[-2,2,5,9],[3,7,10,14]]; bar=beat*4
    for b in range(int(sec/bar)+1):
        ch=chords[(b+seed)%4]; s=int(b*bar*fs); n=min(int(bar*fs*1.02),len(t)-s)
        if n<=0: break
        tt=np.arange(n)/fs
        for i,c in enumerate(ch):
            f=root*2**(c/12); e=np.minimum(1,tt/.05)*np.exp(-tt*1.1); w=sum(np.sin(2*np.pi*f*h*tt+i)/h**1.5 for h in range(1,7)); out[s:s+n,0]+=w*e*.10*(1-.12*i); out[s:s+n,1]+=w*e*.10*(.6+.12*i)
        for k in range(16):
            s2=s+int(k*beat/4*fs); m=min(3000,len(t)-s2)
            if m<=0: break
            q=np.arange(m)/fs; hat=r.normal(size=m)*np.exp(-q*90)*(.05 if k%2 else .08); out[s2:s2+m]+=hat[:,None]
            if k%8==0: out[s2:s2+m]+=(np.sin(2*np.pi*(46+60*np.exp(-q*40))*q)*np.exp(-q*14)*.45)[:,None]
    return np.clip(out*.9,-.98,.98)
def save(p,a):
    w=wave.open(str(p),'wb'); w.setnchannels(2); w.setsampwidth(2); w.setframerate(fs); w.writeframes((a*32767).astype('<i2').tobytes()); w.close()
def ff(*a): subprocess.run(['ffmpeg','-hide_banner','-loglevel','error','-y',*map(str,a)],check=True)
ENC={'flac':['-c:a','flac'],'m4a':['-c:a','aac','-b:a','96k'],'alac':['-c:a','alac'],'mp3':['-c:a','libmp3lame','-b:a','96k'],'opus':['-c:a','libopus','-b:a','64k'],'ogg':['-c:a','libvorbis','-q:a','2'],'wv':['-c:a','wavpack'],'hi':['-c:a','flac','-ar','96000','-sample_fmt','s32'],'tta':['-c:a','tta']}
A=[('板面图形','雾港三重奏',2024,'爵士','flac',14,['沙与铜','七分之一处','节线','四角固定','对称破缺','共振峰','落沙']),('等高线','雾港三重奏',2021,'爵士','m4a',5,['海拔一千二','鞍部','雪线以下','背风坡','岭脊']),
('南站以南','林野北',2023,'民谣','opus',5,['最后一班','铁皮棚','候车','向南十里']),('暖潮','蓝鲸广播',2022,'电子','ogg',5,['内波','温跃层','黑潮支流','潮间带','涌浪','平流']),
('Slow Glass','Ines Hartvig',2025,'Ambient','hi',4,['Slow Glass','Lead Crystal','Annealing','Prince Rupert']),('Nachtfahrt','Kollektiv Ost',2019,'Electronic','mp3',5,['Weiche 9','Gegengleis','Signal Halt','Ankunft 04:10']),
('夜の測量','三輪ハル',2020,'J-Pop','m4a',5,['夜の測量','三角点','水準器','方位角','残像']),('Salt Roads','Marrow & Tide',2018,'Folk','alac',4,['Salt Roads','Ferry Bell','Low Water']),
('第十三弦','顾弦 / 沈砚',2017,'古琴','wv',4,['泛音','走手音','散板','收势']),('Tidal Locking','Orrery',2026,'Post-Rock','tta',4,['Perihelion','Tidal Locking','Libration'])]
n=0
for i,(al,ar,y,g,e,sec,ts) in enumerate(A):
    d=O/ar.replace('/','、')/al; d.mkdir(parents=True)
    for k,t in enumerate(ts):
        s=sec if al!='板面图形' else [14,13,12,11,10,10,10][k]; w=T/'x.wav'; save(w,music(s,[110,98,123.5,130.8,87.3][i%5],i*10+k)); x={'alac':'m4a','hi':'flac'}.get(e,e)
        m=dict(title=t,artist=ar,album=al,date=str(y),genre=g,track=f'{k+1}/{len(ts)}'); 
        if k==1: m['composer']='沈砚'
        if e=='mp3': ff('-i',w,*sum((['-metadata',f'{a}={b}'] for a,b in m.items()),[]),*ENC[e],'-id3v2_version','3',d/f'{k+1:02d} {t}.{x}')
        else: ff('-i',w,*sum((['-metadata',f'{a}={b}'] for a,b in m.items()),[]),*ENC[e],d/f'{k+1:02d} {t}.{x}')
        n+=1
B=O/'雾港三重奏/板面图形'
(B/'02 七分之一处.lrc').write_text('[ti:七分之一处]\n'+''.join(f'[00:{int(a):02d}.{int(a%1*100):02d}]{z}\n[00:{int(a):02d}.{int(a%1*100):02d}]{q}\n' for a,z,q in [(0.4,'把沙子撒在铜板上','Scatter the sand on a copper plate'),(2.6,'弓毛擦过边缘','Draw the bow along its edge'),(4.8,'声音替我们画图','Let the sound draw for us'),(7.0,'手指按住七分之一处','A finger rests one seventh of the way'),(9.2,'安静的地方留下线','Lines remain where it is quiet'),(11.2,'线与线之间都是震动','And everything between them trembles')]),'utf-8')
# one file + cue sheet, GBK encoded like old rips
d=O/'CUE 整轨'; d.mkdir(); save(T/'c.wav',np.concatenate([music(4,110,91),music(4,98,92),music(5,123.5,93)])); ff('-i',T/'c.wav','-c:a','flac',d/'整轨.flac')
(d/'整轨.cue').write_bytes('PERFORMER "雾港三重奏"\r\nTITLE "CUE 整轨"\r\nREM DATE 2016\r\nFILE "整轨.flac" WAVE\r\n  TRACK 01 AUDIO\r\n    TITLE "第一段"\r\n    INDEX 01 00:00:00\r\n  TRACK 02 AUDIO\r\n    TITLE "第二段"\r\n    INDEX 01 00:04:00\r\n  TRACK 03 AUDIO\r\n    TITLE "第三段"\r\n    INDEX 01 00:08:00\r\n'.encode('gb18030'))
(O/'清单.m3u8').write_text('#EXTM3U\n雾港三重奏/板面图形/01 沙与铜.flac\n./林野北/南站以南/01 最后一班.opus\n雾港三重奏\\等高线\\01 海拔一千二.m4a\n','utf-8')
# ID3 text written as raw GBK by old Windows software
ff('-i',T/'c.wav','-t','5','-map_metadata','-1','-c:a','libmp3lame','-b:a','96k','-write_xing','0','-id3v2_version','0',T/'g.mp3')
def fr(i,b): return i.encode()+len(b).to_bytes(4,'big')+b'\0\0'+b
def ss(n): return bytes([(n>>21)&127,(n>>14)&127,(n>>7)&127,n&127])
b=b''.join(fr(i,b'\0'+v.encode('gb18030')) for i,v in (('TIT2','海拔一千二'),('TPE1','雾港三重奏'),('TALB','旧硬盘')))
(O/'gbk.mp3').write_bytes(b'ID3\3\0\0'+ss(len(b))+b+(T/'g.mp3').read_bytes())
# one file per format
d=O/'格式'; d.mkdir()
for p in sorted(F.iterdir()):
    e=p.name.split('.',1)
    if e[0]!='t' or p.is_dir(): continue
    x=p.suffix[1:]
    if x in ('au','aiff','caf','w64','voc','thd','mlp','dts','wma','ac3','eac3','mp2','tta','wv','flac','m4a','mka','ogg','opus','spx','mp3','adx','aptx','sbc','gsm'):
        q=d/p.name; m=[]
        try: ff('-t','4' if x!='mp3' else '6','-i',p,'-map','0:a','-c','copy','-metadata','album=格式','-metadata',f'title={e[1]}',q)
        except Exception: shutil.copy(p,q)
    else: shutil.copy(p,d/p.name)
for q in ('nsf','vgz','mptm','mod','s3m','xm','it','mid','ape','mpc','shn'):
    c=[p for p in F.glob(f'extra/*.{q}')]
    if c: shutil.copy(c[0],d/f't.{q}')
x=O/'坏文件'; x.mkdir(); (x/'broken.flac').write_bytes(rng.bytes(30000)); (x/'broken.mp3').write_bytes(b''); (x/'broken.dsf').write_bytes((F/'t.dsf').read_bytes()[:60]); (x/'broken.m4a').write_bytes((F/'t.m4a').read_bytes()[:4000])
Z=O.parent/'archives'; Z.mkdir(exist_ok=True); b=(d/'t.opus').read_bytes()
with zipfile.ZipFile(Z/'压缩包.zip','w') as z: z.writestr('解压专辑/一号.opus',b); z.writestr('解压专辑/说明.txt','x'); z.writestr('../逃逸.opus',b)
import py7zr
with py7zr.SevenZipFile(Z/'seven.7z','w') as s: s.writestr(b,'七号文件夹/二号.opus')
(Z/'damaged.zip').write_bytes(rng.bytes(3000))
print(n,'album tracks;',sum(f.stat().st_size for f in O.rglob('*') if f.is_file())/1e6,'MB')
