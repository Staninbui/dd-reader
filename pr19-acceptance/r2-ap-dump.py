import re,zlib,sys
d=open(sys.argv[1],'rb').read()
objs={int(m.group(1)):m.group(2) for m in re.finditer(rb'(?m)^(\d+) 0 obj\s(.*?)\sendobj',d,re.S)}
for n,o in objs.items():
    if b'/Subtype /FreeText' in o:
        head=o[-400:]
        ap=re.search(rb'/AP\s*<<\s*/N\s*(\d+) 0 R',o)
        da=re.findall(rb'/DA\s*(\S+)',o)
        rect=re.findall(rb'/Rect\s*\[([^\]]*)\]',o)
        print('annot',n,'AP=',ap and int(ap.group(1)),'DA=',da[-1:] ,'Rect=',rect[-1:],'AKExtras=',b'AAPL:AKExtras' in o)
        if ap:
            s=objs[int(ap.group(1))]
            head_,_,body=s.partition(b'stream')
            body=body.strip().rsplit(b'endstream',1)[0].lstrip(b'\r\n')
            try: body=zlib.decompressobj().decompress(body)
            except Exception as e: print(' decompress',e)
            print(' apdict',head_.replace(b'\n',b' ')[:300]); print(' stream',body[:300])
