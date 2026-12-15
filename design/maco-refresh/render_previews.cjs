// Render the authored SVG, without running a browser or altering the reference image.
const fs = require('fs');
const path = require('path');
const tools = process.env.MACO_DESIGN_TOOLS || '/Volumes/WD_BLACK/.maco-codex-validation/2026-12-15/design-tools';
const { Resvg } = require(path.join(tools,'node_modules/@resvg/resvg-js'));
const root = process.env.MACO_DESIGN_OUT || path.join(__dirname,'output');
const fontFiles = ['/System/Library/Fonts/HelveticaNeue.ttc','/System/Library/Fonts/Menlo.ttc'];
const assetRoot='/System/Library/AssetsV2/com_apple_MobileAsset_Font7';
if (fs.existsSync(assetRoot)) for (const a of fs.readdirSync(assetRoot)) {
  const p=path.join(assetRoot,a,'AssetData/PingFang.ttc');
  if(fs.existsSync(p)) fontFiles.push(p);
}
fs.mkdirSync(path.join(root,'png'),{recursive:true});
for(const name of fs.readdirSync(path.join(root,'svg')).filter(n=>n.endsWith('.svg'))){
  const svg=fs.readFileSync(path.join(root,'svg',name),'utf8');
  const png=new Resvg(svg,{font:{fontFiles,loadSystemFonts:false,defaultFontFamily:'PingFang SC'},fitTo:{mode:'width',value:1440}}).render().asPng();
  fs.writeFileSync(path.join(root,'png',name.replace('.svg','.png')),png);
}
console.log('Rendered all editable artboards to PNG');
