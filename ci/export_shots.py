'''Export named storefront screenshots from an xcresult attachment manifest.'''
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

LANGUAGES = ('en', 'zh-Hans', 'zh-Hant', 'ja')
SHOTS = ('01-forecast', '02-reconcile', '03-home', '04-add', '05-reminders', '06-stats', '07-paywall')
EXPECTED = {f'store-{language}-{shot}' for language in LANGUAGES for shot in SHOTS}
SHOT = re.compile(r'^(store-(zh-Hans|zh-Hant|en|ja)-(0[1-7]-[a-z]+))(?=[_.]|$)')


def collect(attachments, output):
    results = {}
    manifest = json.loads((attachments / 'manifest.json').read_text(encoding='utf-8'))
    for test in manifest:
        for item in test['attachments']:
            match = SHOT.match(item.get('suggestedHumanReadableName', ''))
            source = attachments / item['exportedFileName']
            if not match or match[1] not in EXPECTED or source.suffix.lower() != '.png' or not source.is_file():
                continue
            target = output / match[2] / (match[3] + '.png')
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, target)
            shutil.copy2(source, output / (match[1] + '.png'))
            results[match[1]] = target
    return results


def main():
    result, output = map(Path, sys.argv[1:3])
    stage = output / 'attachments'
    stage.mkdir(parents=True, exist_ok=True)
    subprocess.run(['xcrun', 'xcresulttool', 'export', 'attachments', '--path', str(result),
                    '--output-path', str(stage)], check=True)
    results = collect(stage, output)
    missing = EXPECTED - results.keys()
    if missing:
        sys.exit(f'Expected {len(EXPECTED)} storefront captures, got {len(results)}. Missing: {", ".join(sorted(missing))}.')
    print(f'Exported {len(results)} captures to {output}.')


if __name__ == '__main__':
    main()
