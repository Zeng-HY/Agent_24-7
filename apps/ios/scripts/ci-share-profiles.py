"""Resolve the app and share profiles for the existing distribution identity.

No private keys are exported. The registered App Group must first be assigned in
Apple Developer. Do not replace an existing profile that lacks the group.
"""
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

TEAM = 'CPSVJ7235A'
APP = 'com.pocketagentdesk.teleply'
GROUP = 'group.com.pocketagentdesk.teleply.media'


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def apple(*args):
    result = subprocess.run(['app-store-connect', *args, '--json'], capture_output=True, text=True, timeout=90)
    require(result.returncode == 0, 'Apple signing operation failed: ' + ' '.join(args[:2]))
    for raw in (result.stdout, result.stderr):
        for match in re.finditer(r'(?m)^\s*[\[{]', raw):
            try:
                data = json.JSONDecoder().raw_decode(raw[match.start():].lstrip())[0]
            except ValueError:
                continue
            if isinstance(data, list) and all(isinstance(row, dict) for row in data):
                return data
            if isinstance(data, dict) and 'attributes' in data:
                return [data]
    raise SystemExit('Cannot validate the Apple response')


def app_id(name):
    rows = apple('bundle-ids', 'list', '--bundle-id-identifier', name)
    matches = [row for row in rows if row['attributes'].get('identifier') == name]
    require(len(matches) == 1, 'Missing or ambiguous bundle identifier: ' + name)
    row = matches[0]
    require(row['attributes'].get('seedId') == TEAM and row['attributes'].get('platform') in ('IOS', 'UNIVERSAL'),
            'Unexpected team or platform')
    features = apple('bundle-ids', 'capabilities', row['id'])
    require(any(f['attributes'].get('capabilityType') == 'APP_GROUPS' for f in features),
            'Assign the Teleply media App Group in Apple Developer first: ' + name)
    return row['id']


def provision(path):
    p = subprocess.run(['security', 'cms', '-D', '-i', str(path)], capture_output=True)
    require(p.returncode == 0, 'Cannot decode provisioning profile')
    return plistlib.loads(p.stdout)


def distribution_id():
    # Match the certificate already used by the signed Live Activity extension.
    roots = [Path.home() / 'Library' / folder / 'Provisioning Profiles'
             for folder in ('MobileDevice', 'Developer/Xcode/UserData')]
    items = []
    for root in roots:
        for path in root.glob('*.mobileprovision'):
            profile = provision(path)
            if profile['Entitlements'].get('application-identifier') == TEAM + '.' + APP + '.island':
                items.extend(profile['DeveloperCertificates'])
    require(len(set(items)) == 1, 'The existing widget profile must identify one distribution certificate')
    der = items[0]
    output = subprocess.check_output(['openssl', 'x509', '-inform', 'DER', '-noout', '-serial'], input=der)
    serial = int(output.decode().split('=')[-1].strip(), 16)
    certs = apple('certificates', 'list')
    matches = [r['id'] for r in certs if r['attributes']['certificateType'] in ('DISTRIBUTION', 'IOS_DISTRIBUTION')
               and int(r['attributes']['serialNumber'], 16) == serial]
    require(len(matches) == 1, 'No unique matching Apple distribution certificate')
    return matches[0], der


def validate(profile, name, certificate):
    ent = profile.get('Entitlements', {})
    require(ent.get('application-identifier') == TEAM + '.' + name, 'Provisioning profile for wrong app')
    require(GROUP in ent.get('com.apple.security.application-groups', []), 'Shared container missing in ' + name)
    require(certificate in profile.get('DeveloperCertificates', []), 'Wrong distribution certificate')
    require(not ent.get('get-task-allow') and not profile.get('ProvisionedDevices'), 'Not an App Store profile')
    if name == APP:
        require(ent.get('aps-environment') == 'production', 'Push missing')
        require(ent.get('com.apple.developer.associated-domains'), 'Associated domains missing')


def install(name, bundle, cert_id, certificate):
    label = 'Teleply Share App Store' if name.endswith('.share') else 'Teleply Media App Store'
    rows = apple('bundle-ids', 'profiles', '--bundle-ids', bundle, '--type', 'IOS_APP_STORE')
    matches = [r for r in rows if r['attributes'].get('name') == label]
    if not matches:
        require(os.environ.get('TELEPLY_CREATE_PROFILES') == '1', 'Create a profile before release: ' + label)
        matches = apple('profiles', 'create', bundle, '--certificate-ids', cert_id,
                        '--type', 'IOS_APP_STORE', '--name', label)
    require(len(matches) == 1 and matches[0]['attributes']['profileState'] == 'ACTIVE',
            'Check existing profile in Apple Developer: ' + label)
    profile_id = matches[0]['id']
    with tempfile.TemporaryDirectory() as folder:
        apple('profiles', 'get', profile_id, '--save', '--profiles-dir', folder)
        candidates = list(Path(folder).glob('*.mobileprovision'))
        require(len(candidates) == 1, 'Expected one signed profile')
        validate(provision(candidates[0]), name, certificate)
    apple('profiles', 'get', profile_id, '--save')
    print('Verified signing profile:', label)


def main():
    identifiers = {name: app_id(name) for name in (APP, APP + '.share')}
    cert_id, certificate = distribution_id()
    for name, bundle in identifiers.items():
        install(name, bundle, cert_id, certificate)


if __name__ == '__main__':
    main()
