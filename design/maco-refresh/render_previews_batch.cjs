// Batch authored SVG artboards so the 78 MB Chinese font is parsed once per batch.
// Requires the same resvg installation as render_previews.cjs and Python Pillow.
const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');
const tools = process.env.MACO_DESIGN_TOOLS || '/Volumes/WD_BLACK/.maco-codex-validation/2026-12-15/design-tools';
const { Resvg } = require(path.join(tools, 'node_modules/@resvg/resvg-js'));
const root = process.env.MACO_DESIGN_OUT || path.join(__dirname, 'output');
const fontFiles = ['/System/Library/Fonts/HelveticaNeue.ttc', '/System/Library/Fonts/Menlo.ttc'];
const assetRoot = '/System/Library/AssetsV2/com_apple_MobileAsset_Font7';
if (process.env.MACO_PREVIEW_FONT_DIR) {
  for (const name of fs.readdirSync(process.env.MACO_PREVIEW_FONT_DIR)) fontFiles.push(path.join(process.env.MACO_PREVIEW_FONT_DIR,name));
} else if (fs.existsSync(assetRoot)) for (const a of fs.readdirSync(assetRoot)) {
  const p = path.join(assetRoot, a, 'AssetData/PingFang.ttc');
  if (fs.existsSync(p)) fontFiles.push(p);
}
let names = JSON.parse(fs.readFileSync(path.join(root,'scenes.json'),'utf8')).map(b=>b.slug);
if (process.argv.includes('--supplement-only')) {
  const original = path.join(__dirname,'output','png');
  const added = new Set(JSON.parse(fs.readFileSync(path.join(root,'coverage.json'),'utf8')).map(b=>b.slug));
  fs.mkdirSync(path.join(root,'png'),{recursive:true});
  for (const slug of names) if (!added.has(slug)) fs.copyFileSync(path.join(original,slug+'.png'),path.join(root,'png',slug+'.png'));
  names=names.filter(slug=>added.has(slug));
}
const tmp = path.join(root, '.render-batches');
fs.mkdirSync(tmp, { recursive: true });
fs.mkdirSync(path.join(root,'png'), { recursive: true });
for (let offset = 0; offset < names.length; offset += 6) {
  const batch = names.slice(offset, offset + 6);
  const source = '<svg xmlns="http://www.w3.org/2000/svg" width="1440" height="' + batch.length * 1000 + '">' +
    batch.map((slug, i) => fs.readFileSync(path.join(root, 'svg', slug + '.svg'),'utf8').replace('<svg ', '<svg x="0" y="' + i * 1000 + '" ')).join('') + '</svg>';
  const rendered = new Resvg(source, { font: { fontFiles, loadSystemFonts: false, defaultFontFamily:'PingFang SC' } }).render();
  const png = path.join(tmp,'batch-'+offset+'.png');
  fs.writeFileSync(png, rendered.asPng());
  fs.writeFileSync(path.join(tmp,'batch-'+offset+'.json'), JSON.stringify(batch));
  console.log('Rendered',offset+batch.length,'/',names.length);
}
const split = spawnSync(process.env.PYTHON || 'python3', ['-c', `
from PIL import Image, ImageDraw, ImageFont
from pathlib import Path
import json,sys
root=Path(sys.argv[1])
for metadata in (root/'.render-batches').glob('*.json'):
 names=json.loads(metadata.read_text())
 with Image.open(metadata.with_suffix('.png')) as sheet:
  for index,name in enumerate(names): sheet.crop((0,index*1000,1440,(index+1)*1000)).save(root/'png'/(name+'.png'))
names=json.loads((root/'coverage.json').read_text())
font=ImageFont.truetype('/System/Library/Fonts/HelveticaNeue.ttc',14)
cols=4;tilew=360;tileh=278
sheet=Image.new('RGB',(cols*tilew,((len(names)+cols-1)//cols)*tileh),'#e4e8df')
for index,board in enumerate(names):
 with Image.open(root/'png'/(board['slug']+'.png')) as im:
  im.thumbnail((344,239));x=index%cols*tilew+8;y=index//cols*tileh+8;sheet.paste(im,(x,y))
  ImageDraw.Draw(sheet).text((x,y+242),board['slug'],font=font,fill='#171b19')
sheet.save(root/'contact-sheet.png')
`, root], { encoding:'utf8' });
if (split.status !== 0) throw new Error(split.stderr || 'Preview split failed');
console.log('Created artboard PNGs and supplemental contact sheet');
