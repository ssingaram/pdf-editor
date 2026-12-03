import json, base64, os
import os
VERSION = os.environ.get('APP_VERSION') or open('VERSION').read().strip()
t = open('template.html').read().replace('__VER__', VERSION)
def lib(p): return open(p).read().replace('</script', '<\\/script').replace('�', '\\uFFFD')
parts = {'/*PDFJS*/': lib('node_modules/pdfjs-dist/build/pdf.min.js'),
         '/*PDFLIB*/': lib('node_modules/pdf-lib/dist/pdf-lib.min.js'),
         '/*WORKER*/': lib('node_modules/pdfjs-dist/build/pdf.worker.min.js'),
         '/*FONTKIT*/': lib('node_modules/@pdf-lib/fontkit/dist/fontkit.umd.min.js'),
         '/*TESS*/': lib('node_modules/tesseract.js/dist/tesseract.min.js'),
         '/*APP*/': lib('app.js')}
# replace placeholders in template order without rescanning inserted code
for k, v in parts.items():
    i = t.index(k); t = t[:i] + v + t[i + len(k):]
assets = json.dumps({
    'core': open('node_modules/tesseract.js-core/tesseract-core-simd-lstm.wasm.js').read(),
    'worker': open('node_modules/tesseract.js/dist/worker.min.js').read(),
    'lang': base64.b64encode(open('node_modules/@tesseract.js-data/eng/4.0.0_best_int/eng.traineddata.gz', 'rb').read()).decode()
}, ensure_ascii=True)
os.makedirs('dist', exist_ok=True)
open('dist/ocr-assets.json', 'w').write(assets)
k = '/*OCRASSETS*/'
open('dist/index.html', 'w').write(t.replace(k, ''))
open('pdf-editor.html', 'w').write(t.replace(k, assets.replace('</', '<\\/')))
for f in ['dist/index.html', 'dist/ocr-assets.json', 'pdf-editor.html']: print(f, os.path.getsize(f))
