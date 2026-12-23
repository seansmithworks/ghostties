import sys,re
out=[];on=False
for l in open(sys.argv[1],errors='replace'):
    if 'Thread_' in l: 
        if on: break
        on='main-thread' in l
    if on: out.append(re.sub(r'^[\s+!:|]+','',l.rstrip())[:230])
print(len(out),'lines'); print('\n'.join(out[45:420]))
