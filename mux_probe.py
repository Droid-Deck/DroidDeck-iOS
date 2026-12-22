import socket,struct,plistlib,re
def req(m):
    s=socket.create_connection(('127.0.0.1',27015),5); s.settimeout(5)
    b=plistlib.dumps(dict(m,ClientVersionString='probe',ProgName='probe',kLibUSBMuxVersion=3))
    s.sendall(struct.pack('<IIII',16+len(b),1,8,1)+b)
    h=b''
    while len(h)<16: h+=s.recv(16-len(h))
    n=struct.unpack('<IIII',h)[0]-16; d=b''
    while len(d)<n: d+=s.recv(n-len(d))
    return plistlib.loads(d)
for t in ('ListDevices','ReadBUID','ListListeners'):
    try: r=req({'MessageType':t}); print(t, re.sub(r'[0-9A-Fa-f]{8}-[0-9A-Fa-f-]{16,}','<id>',str(r))[:900])
    except Exception as e: print(t,'ERR',repr(e))
