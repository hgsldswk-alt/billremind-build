'''Render export options using the CI-provided signing configuration.'''
import os
from pathlib import Path
import plistlib
import sys

options = plistlib.loads(Path(__file__).with_name('ExportOptions.plist').read_bytes())
options['teamID'] = os.environ['TEAM_ID']
app_id = os.environ.get('APP_ID', 'com.hgsldswk.billremind')
options['provisioningProfiles'] = {
    app_id: os.environ.get('APP_PROFILE', 'BillRemind AppStore'),
    app_id + '.widget': os.environ.get('WIDGET_PROFILE', 'BillRemind Widget AppStore'),
}
sys.stdout.buffer.write(plistlib.dumps(options))
