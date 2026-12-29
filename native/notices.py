"""Collects the licences of everything in the bookcore library (run after changing its dependencies)."""
import json, os, subprocess, glob
here = os.path.dirname(os.path.abspath(__file__))
m = json.loads(subprocess.check_output(['cargo', 'metadata', '--format-version', '1', '--manifest-path', here + '/bookcore/Cargo.toml']))
keep = {l.split()[0] + ' ' + l.split()[1].lstrip('v') for l in subprocess.check_output(['cargo', 'tree', '--manifest-path', here + '/bookcore/Cargo.toml', '-e', 'normal', '--prefix', 'none', '--target', 'all'], text=True).splitlines() if l.strip()}
out = []
for p in sorted(m['packages'], key=lambda p: p['name']):
    if f"{p['name']} {p['version']}" not in keep or p['name'] == 'bookcore': continue
    d = os.path.dirname(p['manifest_path'])
    files = [f for f in sorted(glob.glob(d + '/*')) if os.path.isfile(f) and os.path.basename(f).upper().startswith(('LICENSE', 'LICENCE', 'COPYING', 'NOTICE', 'COPYRIGHT', 'UNLICENSE'))]
    # one is enough where there is a choice
    pick = [f for f in files if 'MIT' in f.upper()] or files
    text = '\n\n'.join(open(f, encoding='utf-8', errors='replace').read().strip() for f in pick) or 'Licence: ' + str(p['license'])
    out.append(f"{p['name']} {p['version']}\n{text}")
    if not files: print('no file:', p['name'], p['license'], p['authors'])
os.makedirs(here + '/../app/assets/licenses', exist_ok=True)
open(here + '/../app/assets/licenses/bookcore.txt', 'w').write(('\n' + '-' * 40 + '\n').join(out))
print(len(out), 'packages')
lic = {p['license'] for p in m['packages'] if f"{p['name']} {p['version']}" in keep}; print(lic)
