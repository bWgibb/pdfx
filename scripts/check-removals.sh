#!/bin/bash
# Inspect only synthetic integration outputs. Poppler is independent of PDFKit.
set -euo pipefail
cd "$(dirname "$0")/../.build/native"
export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH
qpdf --check notes-test.pdf
qpdf --check removal-test.pdf
pdftotext notes-test.pdf - | grep -F 'Check the conduit'
test "$(pdftotext removal-test.pdf - | tr -d '[:space:]' | wc -c)" -eq 0
pdftoppm -r 72 removal-test.pdf probe-masks
python3 - <<'PY'
from pathlib import Path
for i in range(1,6):
 p=Path(f"probe-masks-{i}.ppm")
 raw=p.read_bytes().split(b'\n',3)
 w,h=map(int,raw[1].split())
 def pixel(x,y):
  if i>1:
   x-=20;y-=15
   if i==3:x,y=y,560-x
   if i==4:x,y=560-x,755-y
   if i==5:x,y=755-y,x
  k=((h-y-1)*w+x)*3
  return tuple(raw[3][k:k+3])
 black=[pixel(x,y) for x in range(36,475,3) for y in range(684,738,3)]
 white=[pixel(x,y) for x in range(174,255,2) for y in range(603,655,2)]
 blue=pixel(120,620)
 print('sheet',i,w,h,'black ceiling',max(map(max,black)),'white floor',min(map(min,white)),'untouched blue',blue)
 assert max(map(max,black))<5 and min(map(min,white))>250 and blue[2]>140 and blue[0]<80
 p.unlink()
PY
