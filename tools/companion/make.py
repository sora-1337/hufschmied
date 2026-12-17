import re
import os
here = os.path.dirname(os.path.abspath(__file__)) + os.sep
root = os.path.dirname(os.path.dirname(here.rstrip(os.sep))) + os.sep
t=open(here+'Build-HorsePictures.template.ps1',encoding='utf-8').read().replace('\r\n','\n')
cs=open(here+'PackBuilder.cs',encoding='utf-8').read().replace('\r\n','\n').rstrip('\n')
assert "\n'@" not in cs
out=t.replace('#@PACKBUILDER@#',cs)
bad=[c for c in out if ord(c)>127]
assert not bad, bad[:5]
open(root + 'Build-HorsePictures.ps1','w',encoding='ascii',newline='').write(out.replace('\n','\r\n'))
print('ok',len(out))
