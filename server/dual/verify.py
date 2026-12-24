"""Local only. Use the packaged sample; don't log input or transcriptions."""
import argparse,base64,hashlib,http.client,json,secrets,subprocess,sys,time
from pathlib import Path
sys.path.insert(0,str(Path.home()/'nb-transcribe'))
from transcribe_api import WS


def sample():
    home=Path.home()
    return subprocess.check_output([str(home/'nb-transcribe/ffmpeg.exe'),'-v','error','-nostdin',
                                    '-i',str(home/'CapsWriter-Offline/models/demo.mp3'),'-t','3.8',
                                    '-ac','1','-ar','16000','-f','f32le','pipe:1'])


def recognize(ws,pcm):
    tid=secrets.token_hex(16)
    start=time.time()
    def send(data,final):
        ws.send(json.dumps(dict(task_id=tid,source='mic',time_start=start,
            data=base64.b64encode(data).decode(),is_final=final,seg_duration=60,
            seg_overlap=4,context='',language='auto')))
    for i in range(0,len(pcm),16000):
        send(pcm[i:i+16000],False)
    t=time.monotonic()
    send(b'',True)
    while True:
        r=json.loads(ws.recv())
        if r.get('task_id')==tid and r.get('is_final'):
            text=r.get('text','').strip()
            assert text,'empty sample'
            print('asr',round((time.monotonic()-t)*1000),'ms',len(text),'chars',
                  hashlib.sha256(text.encode()).hexdigest()[:16],flush=True)
            return text


def polish(port):
    c=http.client.HTTPConnection('127.0.0.1',port,timeout=30)
    t=time.monotonic()
    req=dict(messages=[dict(role='user',content='Reply with exactly the word blue.')],
             model='qwen',max_tokens=32,temperature=0,stream=False)
    c.request('POST','/v1/chat/completions',json.dumps(req),{'Content-Type':'application/json'})
    r=c.getresponse()
    assert r.status==200,r.status
    out=json.loads(r.read())['choices'][0]['message']['content']
    c.close()
    print('polish',round((time.monotonic()-t)*1000),'ms','ok' if 'blue' in out.lower() else 'wrong')
    assert 'blue' in out.lower()


if __name__=='__main__':
    ap=argparse.ArgumentParser()
    ap.add_argument('ports',type=int,nargs='+')
    ap.add_argument('--repeat',type=int,default=1)
    args=ap.parse_args()
    pcm=sample()
    expected=None
    for port in args.ports:
        print('Checking',port,flush=True)
        ws=WS(f'ws://127.0.0.1:{port}',30)
        try:
            for _ in range(args.repeat):
                text=recognize(ws,pcm)
                if expected is not None:assert text==expected, 'inconsistent recognition'
                expected=text
        finally:
            ws.close()
        polish(port+1)
