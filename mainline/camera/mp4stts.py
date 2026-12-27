import struct,sys
if len(sys.argv)!=2: sys.exit("usage: mp4stts.py FILE.mp4")
try: d=open(sys.argv[1],'rb').read()
except OSError as e: sys.exit("mp4stts: %s"%e)
found=0
def boxes(b,s,e):
    while s+8<=e:
        sz,t=struct.unpack('>I4s',b[s:s+8]);h=8
        if sz==1: sz=struct.unpack('>Q',b[s+8:s+16])[0];h=16
        if sz==0: sz=e-s
        yield t.decode('latin1'),s+h,s+sz; s+=sz
def find(b,s,e,path):
    for t,a,z in boxes(b,s,e):
        if t==path[0]:
            if len(path)==1: yield a,z
            else: yield from find(b,a,z,path[1:])
for ta,tz in find(d,0,len(d),['moov','trak']):
    hd=[x for x in find(d,ta,tz,['mdia','hdlr'])]
    if not hd or d[hd[0][0]+8:hd[0][0]+12]!=b'vide': continue
    mh=list(find(d,ta,tz,['mdia','mdhd']))[0]; ts=struct.unpack('>I',d[mh[0]+12:mh[0]+16])[0]
    a,z=list(find(d,ta,tz,['mdia','minf','stbl','stts']))[0]
    n=struct.unpack('>I',d[a+4:a+8])[0]; deltas=[]
    for i in range(n):
        c,dl=struct.unpack('>II',d[a+8+i*8:a+16+i*8]); deltas+= [dl]*c
    if not deltas: continue
    found=1
    tot=sum(deltas)/ts
    print("frames",len(deltas),"duration %.2f s"%tot,"avg fps %.2f"%(len(deltas)/tot))
    big=[(i,x*1000/ts) for i,x in enumerate(deltas) if x/ts>0.05]
    print("gaps>50ms:",len(big),big[:20]); print("max delta ms %.1f"%(max(deltas)*1000/ts))
if not found: sys.exit('mp4stts: no video track with frames in '+sys.argv[1])
