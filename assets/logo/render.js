const { Resvg } = require('@resvg/resvg-js');
const fs = require('fs');
const svg = fs.readFileSync('app_icon.svg', 'utf8');
function out(w, path) {
  const r = new Resvg(svg, { fitTo: { mode: 'width', value: w }, background: 'rgba(0,0,0,0)' });
  fs.writeFileSync(path, r.render().asPng());
  console.log('wrote', path, w);
}
out(1024, 'preview_1024.png');
out(216, 'app_icon_216.png');
