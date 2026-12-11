#!/usr/bin/python3 -I
"""Checks a signed app's identity for a release, from the signature itself: exact team and bundle ID, and only the
entitlements Messages for GoBase needs, each with its expected value.

Usage: check-signature.py ENTITLEMENTS.plist INFO.plist CODESIGN_DETAILS TEAM_ID BUNDLE_ID
       check-signature.py --self-test     (made-up fixtures: one good case and the failures it must catch)
"""
import plistlib
import sys

ALLOWED = {'com.apple.security.personal-information.addressbook', 'keychain-access-groups',
           'com.apple.application-identifier', 'com.apple.developer.team-identifier'}


def fields(details):
    """codesign -dvv lines as key → value (the first of each key, exact values, no substring matching)."""
    out = {}
    for line in details.splitlines():
        key, sep, value = line.partition('=')
        if sep and key not in out:
            out[key.strip()] = value.strip()
    return out


def problems(ents, info, details, team, bundle):
    found = []
    signed = fields(details)
    if set(ents) - ALLOWED:
        found.append('unexpected entitlements: ' + ', '.join(sorted(set(ents) - ALLOWED)))
    if ents.get('com.apple.security.personal-information.addressbook') is not True:
        found.append('no Contacts entitlement')
    if ents.get('keychain-access-groups') != [team + '.' + bundle]:
        found.append('keychain group is not ' + team + '.' + bundle)
    if 'com.apple.application-identifier' in ents and ents['com.apple.application-identifier'] != team + '.' + bundle:
        found.append('application identifier is not ' + team + '.' + bundle)
    if 'com.apple.developer.team-identifier' in ents and ents['com.apple.developer.team-identifier'] != team:
        found.append('team-identifier entitlement is not ' + team)
    if signed.get('TeamIdentifier') != team:
        found.append('not signed by team ' + team)
    if signed.get('Identifier') != bundle or info.get('CFBundleIdentifier') != bundle:
        found.append('bundle ID is not ' + bundle)
    return found


def self_test():
    team, bundle = 'TEAMID1234', 'ai.take66.gobase.messages'
    good = {'com.apple.security.personal-information.addressbook': True, 'keychain-access-groups': [team + '.' + bundle],
            'com.apple.application-identifier': team + '.' + bundle, 'com.apple.developer.team-identifier': team}
    info = {'CFBundleIdentifier': bundle}
    details = 'Identifier=' + bundle + '\nTeamIdentifier=' + team + '\n'
    assert problems(good, info, details, team, bundle) == [], 'the good case passes'
    bad = [
        ({**good, 'com.apple.security.cs.disable-library-validation': True}, info, details),
        ({k: v for k, v in good.items() if k != 'com.apple.security.personal-information.addressbook'}, info, details),
        ({**good, 'keychain-access-groups': ['OTHER.' + bundle]}, info, details),
        ({**good, 'com.apple.application-identifier': team + '.ai.take66.gobase.other'}, info, details),
        ({**good, 'com.apple.developer.team-identifier': 'OTHERTEAM1'}, info, details),
        (good, info, 'Identifier=' + bundle + '\nTeamIdentifier=' + team + 'X\n'),       # longer team: no substring match
        (good, info, 'Identifier=' + bundle + '.evil\nTeamIdentifier=' + team + '\n'),   # longer ID: no substring match
        (good, {'CFBundleIdentifier': 'ai.take66.gobase.other'}, details),
    ]
    for i, (ents, inf, det) in enumerate(bad):
        assert problems(ents, inf, det, team, bundle), 'bad case %d is caught' % i
    print('check-signature self-test: %d failures caught, good case passes' % len(bad))


if __name__ == '__main__':
    if sys.argv[1:] == ['--self-test']:
        self_test()
        sys.exit(0)
    ents_path, info_path, details, team, bundle = sys.argv[1:6]
    ents = plistlib.load(open(ents_path, 'rb'))
    info = plistlib.load(open(info_path, 'rb'))
    found = problems(ents, info, details, team, bundle)
    if found:
        raise SystemExit('Release signature check failed: ' + '; '.join(found))
    print('Signature: team ' + team + ', ' + bundle + ', entitlements ' + ', '.join(sorted(ents)))
