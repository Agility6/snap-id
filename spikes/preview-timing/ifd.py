import sys,struct
d=open(sys.argv[1],'rb').read()
e='<' if d[:2]==b'II' else '>'
u16=lambda o:struct.unpack(e+'H',d[o:o+2])[0]; u32=lambda o:struct.unpack(e+'I',d[o:o+4])[0]
def walk(o,name,depth=0):
    n=u16(o); tags={}
    for i in range(n):
        p=o+2+i*12; t,ty,c,v=u16(p),u16(p+2),u32(p+4),u32(p+8)
        tags[t]=(ty,c,v if not (ty==3 and c==1) else u16(p+8))
    keep={k:tags[k] for k in (0xFE,0x100,0x101,0x103,0x111,0x117,0x14A,0x201,0x202,0x8769) if k in tags}
    print('  '*depth+name, hex(o), {hex(k):v for k,v in keep.items()})
    if 0x14A in tags:
        ty,c,v=tags[0x14A]
        offs=[v] if c==1 else [u32(v+4*k) for k in range(c)]
        for k,s in enumerate(offs): walk(s,f'SubIFD{k}',depth+1)
    nxt=u32(o+2+n*12)
    if nxt and depth==0: walk(nxt,'next',depth)
walk(u32(4),'IFD0')
