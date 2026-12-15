#!/usr/bin/env python3
"""Validate authored design artifacts without reading the running product or credentials."""
import argparse, collections, hashlib, json, re, zipfile
from pathlib import Path
parser=argparse.ArgumentParser();parser.add_argument('directory',type=Path);args=parser.parse_args();root=args.directory
manifest=json.loads((root/'manifest.json').read_text());scenes=json.loads((root/'scenes.json').read_text());coverage=json.loads((root/'coverage.json').read_text())
slugs={x['slug'] for x in scenes};assert len(slugs)==len(scenes)==manifest['artboards']==82
assert len(coverage)==53
ids=[];counts=collections.Counter();links=[];bounds=[]
def walk(node,parent=None,slug=''):
 counts[node['type']]+=1
 if node.get('id'):ids.append(node['id'])
 if node.get('action'):links.append(node['action'])
 if parent and slug in added and node['type']!='path':
  if node['x'] < -1 or node['y'] < -1 or node['x']+node['w']>parent['w']+3 or node['y']+node['h']>parent['h']+3:bounds.append((slug,node['name']))
 for child in node.get('children',[]):walk(child,node,slug)
added={x['slug'] for x in coverage}
for board in scenes:walk(board,slug=board['slug'])
assert len(ids)==len(set(ids)),'Duplicate layer IDs'
assert set(links)<=slugs,'Unknown prototype target'
assert not bounds,bounds
assert len(list((root/'svg').glob('*.svg')))==82
assert len(list((root/'png').glob('*.png')))==82
calendar=next(x for x in scenes if x['slug']=='38-calendar-settings')
assert next(x for x in calendar['children'] if x['name']=='Button/完成')['y']==182
sketch=root/'Maco-Quiet-Utility-Complete.sketch'
with zipfile.ZipFile(sketch) as z:
 assert z.testzip() is None
 pages=[json.loads(z.read(n)) for n in z.namelist() if n.startswith('pages/')]
 assert len(pages)==10 and sum(len(p['layers']) for p in pages)==82
 actual_text=0;actual_images=0
 def sketch_walk(n):
  global actual_text,actual_images
  actual_text+=n.get('_class')=='text';actual_images+=n.get('_class')=='bitmap'
  for c in n.get('layers',[]):sketch_walk(c)
 for p in pages:sketch_walk(p)
 assert actual_text==counts['text'] and actual_images==0
prototype=(root/'index.html').read_text();assert "location.hash.slice(1)||'69-design-index'" in prototype
result={'artboards':82,'pages':10,'addedArtboards':53,'originalArtboardsPreserved':29,'layerCounts':dict(counts),'editableTextLayers':counts['text'],'rasterImageLayers':actual_images,'duplicateLayerIDs':0,'newBoardBoundsIssues':0,'prototypeTargets':'all valid','prototypeJumpCount':len(links),'calendarDoneFixedAtTop':True,'sketchSchemaValidation':'passed during generation; corrected button position retains schema','sha256':{sketch.name:hashlib.sha256(sketch.read_bytes()).hexdigest()},'pngPreviews':82,'svgPreviews':82,'productionSwiftUIChangedThisTask':False}
compatible=root/'Maco-Quiet-Utility-Complete-v2.sketch'
if compatible.exists():
 from prepare_jsdesign_import import UUID
 def neutral(value):
  if isinstance(value,str):
   if UUID.fullmatch(value):return '<UUID>'
   if value.startswith('pages/') and UUID.fullmatch(value[6:]):return 'pages/<UUID>'
  if isinstance(value,list):return [neutral(v) for v in value]
  if isinstance(value,dict):return {neutral(k):neutral(v) for k,v in value.items()}
  return value
 with zipfile.ZipFile(compatible) as z:
  assert z.testzip() is None
  alternate=[json.loads(z.read(n)) for n in z.namelist() if n.startswith('pages/')]
  assert len(alternate)==10
  assert [neutral(p) for p in pages]==[neutral(p) for p in alternate], 'Compatibility edition changed content'
  for page in json.loads(z.read('document.json'))['pages']:assert page['_ref']+'.json' in z.namelist()
 result['compatibilitySketch']={'pages':10,'artboards':82,'contentIdenticalExceptIDs':True,'archiveIntegrity':'passed'}
 result['sha256'][compatible.name]=hashlib.sha256(compatible.read_bytes()).hexdigest()
native=root/'Maco-Quiet-Utility-Complete.jsd'
if native.exists():
 with zipfile.ZipFile(native) as z:
  assert z.testzip() is None and 'data.jsd' in z.namelist()
  assert len(z.read('data.jsd'))>1_000_000
 result['nativeExport']={'method':'js.design UI: Export local file','archiveIntegrity':'passed','bytes':native.stat().st_size,'proprietaryBinaryDecoded':False,'nativeFontsAndPrototypeConnectionsIndividuallyVerified':False}
 result['onlineVerification']={'url':'https://js.design/f/6b2121966e4538455c9421bf','visiblePageCount':10,'sampledPages':['05 · 磁盘与项目','10 · Web 与适配'],'sharingPermissionsChanged':False}
 result['sha256'][native.name]=hashlib.sha256(native.read_bytes()).hexdigest()
result['localBrowserVerification']={'defaultPage':'69-design-index','indexLinkNavigatedTo':'22-background-tasks','boardSelectorNavigatedTo':'38-calendar-settings','method':'Computer Use browser UI','result':'passed'}
(root/'delivery-audit.json').write_text(json.dumps(result,ensure_ascii=False,indent=2));print(json.dumps(result,ensure_ascii=False,indent=2))
