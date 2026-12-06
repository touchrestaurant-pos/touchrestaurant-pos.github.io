#!/usr/bin/env python3
"""Builds the RestoPOS kits from the repo and a Windows release build.

Usage: python3 tools/build_kits.py <release folder> <output folder>
  <release folder>  build/windows/x64/runner/Release (the folder with restaurant_pos.exe)
Makes in <output folder>:
  RestoPOS-New-Client-<version>.zip   one setup for the server PC, tills and a standby PC
  RestoPOS-Upgrade-<version>.zip      for stores on an older version (by hand)
  RestoPOS-Update-<version>.zip       the file an admin loads under Settings > Updates
"""
import json, os, re, shutil, sys, zipfile

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
release, out = sys.argv[1], sys.argv[2]
version = re.search(r"appVersion = '([^']+)'", open(os.path.join(root, 'lib', 'app_version.dart')).read()).group(1)
built = re.search(r"appBuildDate = '([^']+)'", open(os.path.join(root, 'lib', 'app_version.dart')).read()).group(1)
if not os.path.exists(os.path.join(release, 'restaurant_pos.exe')):
    sys.exit('restaurant_pos.exe not found in ' + release)
os.makedirs(out, exist_ok=True)
work = os.path.join(out, '_work')
shutil.rmtree(work, ignore_errors=True)

def crlf(folder):
    for d, _, fs in os.walk(folder):
        for f in fs:
            if f.endswith(('.bat', '.ps1', '.txt')):
                p = os.path.join(d, f)
                b = open(p, 'rb').read().replace(b'\r\n', b'\n').replace(b'\n', b'\r\n')
                open(p, 'wb').write(b)

def app_into(dest):
    shutil.copytree(release, dest)
    json.dump({'version': version, 'built': built}, open(os.path.join(dest, 'version.json'), 'w'))

def zipdir(folder, zpath, top):
    if os.path.exists(zpath):
        os.remove(zpath)
    with zipfile.ZipFile(zpath, 'w', zipfile.ZIP_DEFLATED) as z:
        for d, _, fs in os.walk(folder):
            for f in fs:
                p = os.path.join(d, f)
                z.write(p, os.path.join(top, os.path.relpath(p, folder)))
    return zpath

def stamp(folder):
    for d, _, fs in os.walk(folder):
        for f in fs:
            if f.endswith('.txt'):
                p = os.path.join(d, f)
                t = open(p, encoding='utf-8').read().replace('{{VERSION}}', version).replace('{{BUILT}}', built)
                open(p, 'w', encoding='utf-8').write(t)

# New client
nc = os.path.join(work, 'RestoPOS-New-Client')
shutil.copytree(os.path.join(root, 'kit', 'new-client'), nc)
shutil.copy(os.path.join(root, 'tools', 'local_setup.sql'), os.path.join(nc, '1-SERVER-PC', 'sql', 'local_setup.sql'))
app_into(os.path.join(nc, '2-ALL-PCS', 'RestoPOS'))
stamp(nc); crlf(nc)
a = zipdir(nc, os.path.join(out, f'RestoPOS-New-Client-{version}.zip'), 'RestoPOS-New-Client')

# Upgrade by hand
up = os.path.join(work, 'RestoPOS-Upgrade')
shutil.copytree(os.path.join(root, 'kit', 'upgrade'), up)
app_into(os.path.join(up, 'RestoPOS'))
stamp(up); crlf(up)
b = zipdir(up, os.path.join(out, f'RestoPOS-Upgrade-{version}.zip'), 'RestoPOS-Upgrade')

# Update file for Settings > Updates
ap = os.path.join(work, 'app')
app_into(ap)
c = zipdir(ap, os.path.join(out, f'RestoPOS-Update-{version}.zip'), 'RestoPOS')
shutil.rmtree(work, ignore_errors=True)
for z in (a, b, c):
    print(os.path.basename(z), round(os.path.getsize(z) / 1048576, 1), 'MB')
