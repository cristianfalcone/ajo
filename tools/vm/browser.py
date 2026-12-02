#!/usr/bin/env python3
"""The owner's browser in golden.py's owner scenario: headless Chromium driven over WebDriver by
its chromedriver, with a virtual authenticator (WebAuthn Level 3, section 11.3) standing in for a
person's platform passkey. golden.py copies this file into the developer VM and runs one verb per
step; the browser session lives from the claim to the end of the VM.

  browser.py trust RESULT                trust the local root of a `kit host create --json` result
  browser.py claim RESULT                open its claim link and register a passkey
  browser.py secret ORIGIN APP NAME      store one secret for an App before its first deploy
  browser.py token ORIGIN APP FILE       create a deploy token for an App and write it to FILE, mode 600

The claim link and the token never reach stdout, stderr or an argument list: they stay in this VM.
"""
import json, os, re, secrets, subprocess, sys, time, urllib.error, urllib.request
from pathlib import Path

STATE = Path.home() / '.golden-owner'
DRIVER = 'http://127.0.0.1:9515'
ELEMENT = 'element-6066-11e4-a52e-4f735466cecf'  # the W3C web element identifier
# The snap's policy directory. Chromium 153 ignored the root imported with certutil into the NSS
# database it created, and trusts one listed in its CACertificates policy.
POLICY = '/etc/chromium-browser/policies/managed/ajo-local-root.json'


def fail(message):
    # A failure on the claim page names its path or echoes its URL, and golden.py records stderr.
    sys.exit('[ajo] [error] ' + re.sub(r'/claim/[A-Za-z0-9_-]+', '/claim/<redacted>', message))


class Refused(Exception):
    """A WebDriver error: its code, then the message the run fails with."""


def call(method, path, body=None):
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(DRIVER + path, data, {'Content-Type': 'application/json'}, method=method)
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return json.load(response)['value']
    except urllib.error.HTTPError as e:
        value = json.load(e)['value']
        raise Refused(value.get('error'), f'WebDriver {method} {path}: {value.get("error")}: {value.get("message", "").splitlines()[0]}')


def session():
    s = json.loads((STATE / 'browser.json').read_text())
    return f'/session/{s["session"]}', s['authenticator']


def script(source):
    return call('POST', session()[0] + '/execute/sync', {'script': source, 'args': []})


def until(what, check, seconds=60, shown=True):
    """Waits until `check()` returns a truthy value; fails naming `what` and what the page shows, or
    only its path when not `shown`, for a page that may show a secret."""
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        value = check()
        if value:
            return value
        time.sleep(0.5)
    if not shown:
        fail(f'no {what} after {seconds} s on {script("return location.pathname")}')
    text = script('return location.pathname + ": " + document.body.innerText.slice(0, 600)')
    fail(f'no {what} after {seconds} s; the page shows {text!r}')


def page(source):
    """A check that runs `source` in the page."""
    return lambda: script(source)


# The elements that can take each role the admin is driven by, narrowed by the role and the
# accessible name the browser computes for them.
ROLES = {
    'button': 'button, [role=button]',
    'combobox': 'input, select, [role=combobox]',
    'dialog': 'dialog, [role=dialog]',
    'group': 'fieldset, [role=group]',
}


def element(id, what):
    return call('GET', f'{session()[0]}/element/{id}/{what}')


def search(css, name, role=None, within=None, enabled=False):
    """The first displayed element under `within` that `css` selects whose accessible name is `name`
    (a string, or a pattern it contains) and whose computed role is `role`, or None. A page that
    renders while it is searched makes an element stale: None, to search again."""
    scope = session()[0] + (f'/element/{within}' if within else '')
    try:
        for found in call('POST', scope + '/elements', {'using': 'css selector', 'value': css}):
            id = found[ELEMENT]
            label = element(id, 'computedlabel')
            if not (label == name if isinstance(name, str) else name.search(label)):
                continue
            if role and element(id, 'computedrole') != role:
                continue
            if element(id, 'displayed') and (not enabled or element(id, 'enabled')):
                return id
    except Refused as e:
        if e.args[0] != 'stale element reference':
            raise
    return None


def role(kind, name, within=None, enabled=False):
    """An element by its role and accessible name, as the admin's walkthrough finds it."""
    return until(f'{kind} {getattr(name, "pattern", name)!r}',
                 lambda: search(ROLES[kind], name, kind, within, enabled))


def labelled(name, within=None):
    """A form control by its label's text."""
    return until(f'field {name!r}', lambda: search('input, textarea, select', name, within=within))


def fill(id, text):
    call('POST', f'{session()[0]}/element/{id}/value', {'text': text})


def press(name, within=None):
    call('POST', f'{session()[0]}/element/{role("button", name, within, enabled=True)}/click', {})


def text(within, css):
    """The trimmed text of the first element under `within` that `css` selects, or None."""
    if not within:
        return None
    try:
        found = call('POST', f'{session()[0]}/element/{within}/elements', {'using': 'css selector', 'value': css})
        return found and element(found[0][ELEMENT], 'text').strip()
    except Refused as e:
        if e.args[0] != 'stale element reference':
            raise
    return None


def goto(url):
    call('POST', session()[0] + '/url', {'url': url})


def result(file):
    return json.loads(Path(file).read_text())['result']


def trust(a):
    pem = Path(result(a[0])['root']).read_text()
    der = ''.join(line for line in pem.splitlines() if line and not line.startswith('-----'))
    subprocess.run(['sudo', 'mkdir', '-p', os.path.dirname(POLICY)], check=True)
    subprocess.run(['sudo', 'tee', POLICY], input=json.dumps({'CACertificates': [der]}).encode(),
                   stdout=subprocess.DEVNULL, check=True)
    print(f'Chromium trusts the local root through {POLICY}')


def start():
    with open(STATE / 'chromedriver.log', 'w') as log:
        subprocess.run(['setsid', '-f', 'chromium.chromedriver', '--port=9515'],
                       stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, check=True)
    for _ in range(60):
        try:
            urllib.request.urlopen(DRIVER + '/status', timeout=2).close()
            break
        except OSError:
            time.sleep(0.5)
    created = call('POST', '/session', {'capabilities': {'alwaysMatch': {
        'goog:chromeOptions': {'args': ['--headless=new', '--window-size=1280,900']}}}})
    # A platform authenticator that always consents and verifies, as a person with a device would.
    authenticator = call('POST', f'/session/{created["sessionId"]}/webauthn/authenticator', {
        'protocol': 'ctap2', 'transport': 'internal', 'hasResidentKey': True,
        'hasUserVerification': True, 'isUserConsenting': True, 'isUserVerified': True})
    (STATE / 'browser.json').write_text(json.dumps({'session': created['sessionId'], 'authenticator': authenticator}))
    print(f'{created["capabilities"]["browserName"]} {created["capabilities"]["browserVersion"]} with a virtual authenticator')


def claim(a):
    link = result(a[0])['claim']
    if not link:
        fail('kit host create gave no claim link')
    start()
    goto(link)
    fill(labelled('Email'), 'owner@example.com')
    press('Create account with a passkey')
    until('session after the claim', page('return location.pathname === "/"'))
    path, authenticator = session()
    count = len(call('GET', f'{path}/webauthn/authenticator/{authenticator}/credentials'))
    if count != 1:
        fail(f'the authenticator holds {count} credentials after the claim, not 1')
    print('the owner is signed in with one passkey')


def secret(a):
    origin, app, name = a
    goto(f'{origin}/apps/{app}/settings/secrets')
    until('"Not deployed yet"', page('return document.body.innerText.includes("Not deployed yet")'))
    press('Add secret')
    sheet = role('dialog', 'Add secret')
    fill(labelled('Name', sheet), name)
    fill(labelled('Value', sheet), secrets.token_hex(16))
    press('Add secret', sheet)
    until('stored configuration', page('return document.body.innerText.includes("stored this configuration for the App")'))
    print(f'{name} is stored for {app} before its first deploy')


def token(a):
    origin, app, file = a
    goto(f'{origin}/account/tokens')
    fill(labelled('Name'), 'golden owner')
    fill(role('combobox', re.compile('^App')), app)
    press('Create token')
    # The one-time value is the group's code. Not shown: a token in markup this misses is still in
    # the page's text.
    value = until('token', lambda: text(search(ROLES['group'], 'New token', 'group'), 'code'), shown=False)
    with os.fdopen(os.open(file, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'w') as f:
        f.write(value + '\n')
    print(f'a deploy token for {app} is in {file}')


verbs = {'trust': trust, 'claim': claim, 'secret': secret, 'token': token}
if len(sys.argv) < 3 or sys.argv[1] not in verbs:
    sys.exit(f'usage: browser.py {"|".join(verbs)} ...')
try:
    verbs[sys.argv[1]](sys.argv[2:])
except Refused as e:
    fail(e.args[1])
