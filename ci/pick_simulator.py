'''Select an available iPhone from simctl JSON on standard input.'''
import json
import re
import sys

devices = json.load(sys.stdin)['devices']
candidates = []
for runtime, entries in devices.items():
    version = re.search(r'iOS-(\d+(?:-\d+)*)$', runtime)
    if not version:
        continue
    parts = tuple(map(int, version[1].split('-')))
    for device in entries:
        name = device['name']
        if device.get('isAvailable') and name.startswith('iPhone'):
            candidates.append((parts, '--promax' in sys.argv and 'Pro Max' in name, name, device['udid']))
if not candidates:
    sys.exit('No available iPhone simulator.')
print(max(candidates)[-1])
