"""crash.py <report.ips>: exception and crashed thread of an iOS crash report"""
import json, sys
t = open(sys.argv[1], encoding='utf8').read()
j = json.loads(t.split(chr(10), 1)[1])
print(j.get('procLaunch'), j['captureTime'], j['exception'], j.get('termination'), j.get('asi'))
im = j['usedImages']
for i, th in enumerate(j['threads']):
    if th.get('triggered'):
        print('thread', i, th.get('name'), th.get('queue'))
        for f in th['frames'][:45]:
            print('  %-24s %8x  %s' % (im[f['imageIndex']].get('name', '?'), f['imageOffset'], f.get('symbol', '')[:90]))
print('last exception', [('%s %x %s' % (im[f['imageIndex']].get('name'), f['imageOffset'], f.get('symbol', '')[:60])) for f in j.get('lastExceptionBacktrace', [])][:20])
