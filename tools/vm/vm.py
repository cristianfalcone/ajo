#!/usr/bin/env python3
"""Disposable local VMs from an ajo-server HostImage or a cloud image, rootless, with KVM.

  vm.py up NAME IMAGE [--ram MiB] [--cpus N] [--disk SIZE] [--forward HOST:GUEST ...] [--net]
                      [--hostname NAME] [--user USER] [--nocloud [--doas]]
  vm.py ssh NAME [COMMAND...]      run a command, or a shell script from stdin
  vm.py down NAME                  power off and delete everything the VM owns
  vm.py list

IMAGE is a HostImage image.qcow2 or image.qcow2.bz2, or with --nocloud a qcow2 cloud image
that runs cloud-init: it authorizes the image's default user, or with --doas creates USER
with password-less doas (an Alpine cloud image). The VM writes to a copy-on-write overlay,
so the image is never modified. Needs ${AJO_STATE:-~/.local/state/ajo}/tools/bin from tools.sh.
"""
import argparse, bz2, json, os, re, shutil, signal, socket, subprocess, sys, time, zlib
from pathlib import Path

STATE = Path(os.environ.get('AJO_STATE') or Path(os.environ.get('XDG_STATE_HOME') or Path.home() / '.local' / 'state') / 'ajo').expanduser().resolve()
TOOLS = STATE / 'tools' / 'bin'
VMS = STATE / 'vm'


def tool(name):
    path = TOOLS / name
    if not path.exists():
        sys.exit(f'[ajo] [error] {path} missing; run tools.sh first')
    return str(path)


def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


def alive(vm):
    try:
        pid = int((vm / 'qemu.pid').read_text())
        return str(vm / 'disk.qcow2') in (Path('/proc') / str(pid) / 'cmdline').read_text() and pid
    except (FileNotFoundError, ValueError):
        return False


def ssh_args(vm):
    c = json.loads((vm / 'control.json').read_text())
    return [tool('ssh'), '-i', str(vm / 'key'), '-p', str(c['port']), '-o', 'BatchMode=yes',
            '-o', f'UserKnownHostsFile={vm / "known_hosts"}', '-o', 'StrictHostKeyChecking=yes',
            '-o', 'ConnectTimeout=5', f'{c["user"]}@127.0.0.1']


def up(a):
    vm = VMS / a.name
    vm.mkdir(parents=True, mode=0o700)
    image = Path(a.image).resolve()
    base = image
    if image.suffix == '.bz2':
        base = vm / 'base.qcow2'
        with bz2.open(image) as src, base.open('wb') as dst:
            shutil.copyfileobj(src, dst, 1 << 20)
    subprocess.run([tool('qemu-img'), 'create', '-q', '-f', 'qcow2', '-F', 'qcow2', '-b', str(base),
                    str(vm / 'disk.qcow2'), a.disk], check=True)
    subprocess.run([tool('ssh-keygen'), '-q', '-t', 'ed25519', '-N', '', '-f', str(vm / 'key')], check=True)
    port = free_port()
    instance = str(zlib.crc32(a.name.encode()) % 10**8)
    hostname = a.hostname or a.name
    if a.doas and not a.nocloud:
        sys.exit('[ajo] [error] --doas needs --nocloud')
    (vm / 'control.json').write_text(json.dumps({'port': port, 'user': a.user, 'forward': a.forward,
                                                 'sudo': a.nocloud and not a.doas}))
    net = (f'user,id=n0,restrict={"off" if a.net else "on"},ipv6=off,net=169.254.0.0/16,host=169.254.0.2,dhcpstart=169.254.0.20,'
           f'hostfwd=tcp:127.0.0.1:{port}-169.254.0.20:22')
    if a.nocloud:
        # cloud-init's NoCloud seed on a read-only FAT drive labelled cidata. A local seed ends the
        # datasource search at once; Alpine's cloud-init, which has no ds-identify, would otherwise
        # try every local datasource first (GCE's waits 300 s on DHCP).
        seed = vm / 'seed'
        seed.mkdir()
        key = (vm / 'key.pub').read_text().strip()
        # A password-less account that is not locked: sshd without PAM refuses keys for a locked one.
        # cloud-init's own doas rules reject a user name with a hyphen, so the rule is a file.
        user = (f'users:\n  - name: {a.user}\n    lock_passwd: false\n    passwd: "*"\n'
                f'    ssh_authorized_keys: [{key}]\n'
                f'write_files:\n  - path: /etc/doas.d/{a.user}.conf\n    permissions: "0400"\n'
                f'    content: "permit nopass {a.user}\\n"\n'
                if a.doas else f'ssh_authorized_keys:\n  - {key}\n')
        (seed / 'meta-data').write_text(f'instance-id: {instance}\nlocal-hostname: {hostname}\n')
        (seed / 'user-data').write_text(f'#cloud-config\n{user}')
        (seed / 'vendor-data').write_text('')
        extra = ['-drive', f'if=virtio,format=raw,readonly=on,file.driver=vvfat,file.dir={seed},file.label=cidata']
    else:
        # First boot requires the DMI serial to equal the metadata instance id, as on DigitalOcean.
        extra = ['-smbios', f'type=1,serial={instance}']
        (vm / 'metadata.json').write_text(json.dumps({
            '/metadata/v1/id': instance,
            '/metadata/v1/hostname': hostname,
            '/metadata/v1/public-keys': (vm / 'key.pub').read_text()}))
        net += f',guestfwd=tcp:169.254.169.254:80-cmd:{sys.executable} {Path(__file__).resolve()} metadata {vm}'
    for pair in a.forward:
        host, guest = pair.split(':')
        net += f',hostfwd=tcp:127.0.0.1:{host}-169.254.0.20:{guest}'
    subprocess.run([tool('qemu-system-x86_64'), '-machine', 'q35,accel=kvm', '-cpu', 'host',
                    '-m', str(a.ram), '-smp', str(a.cpus), '-nodefaults', '-no-user-config', '-display', 'none',
                    '-serial', f'file:{vm / "serial.log"}', '-drive', f'file={vm / "disk.qcow2"},format=qcow2,if=virtio', *extra,
                    '-netdev', net, '-device', 'virtio-net-pci,netdev=n0',
                    '-daemonize', '-pidfile', str(vm / 'qemu.pid')], check=True)
    deadline = time.monotonic() + 300
    if a.nocloud:
        pin_loopback(vm, a, port, deadline)
        return
    # First boot prints the SSH host key fingerprint on the console; pin exactly that key.
    while time.monotonic() < deadline:
        found = re.search(r'host_key_fingerprint=(SHA256:\S+)', (vm / 'serial.log').read_text(errors='replace'))
        if found:
            break
        if not alive(vm):
            sys.exit('[ajo] [error] QEMU exited during boot; see serial.log')
        time.sleep(2)
    else:
        sys.exit('[ajo] [error] no host key fingerprint on the console after 300 s')
    # sshd may start a moment after the console line; retry until it answers.
    listed = ''
    while not listed and time.monotonic() < deadline:
        scan = subprocess.run([tool('ssh-keyscan'), '-p', str(port), '-t', 'ed25519', '127.0.0.1'],
                              capture_output=True, text=True).stdout
        listed = subprocess.run([tool('ssh-keygen'), '-lf', '-'], input=scan, capture_output=True, text=True).stdout
        time.sleep(0 if listed else 2)
    if found.group(1) not in listed:
        sys.exit('[ajo] [error] guest host key does not match the console fingerprint')
    (vm / 'known_hosts').write_text(scan)
    print(f'[ajo] {a.name} is up: vm.py ssh {a.name}')


def pin_loopback(vm, a, port, deadline):
    # A cloud image prints no fingerprint line vm.py can read. The forward listens on
    # 127.0.0.1 only and the guest is reachable no other way, so the first key served on
    # it is the guest's own; pin it, then wait for cloud-init to authorize our key.
    scan = ''
    while not scan and time.monotonic() < deadline:
        if not alive(vm):
            sys.exit('[ajo] [error] QEMU exited during boot; see serial.log')
        scan = subprocess.run([tool('ssh-keyscan'), '-p', str(port), '-t', 'ed25519', '127.0.0.1'],
                              capture_output=True, text=True).stdout
        time.sleep(0 if scan else 2)
    if not scan:
        sys.exit('[ajo] [error] no SSH host key on the loopback forward after 300 s')
    (vm / 'known_hosts').write_text(scan)
    while time.monotonic() < deadline:
        if subprocess.run(ssh_args(vm) + ['true'], stdin=subprocess.DEVNULL, capture_output=True).returncode == 0:
            print(f'[ajo] {a.name} is up (host key pinned from the loopback forward): vm.py ssh {a.name}')
            return
        time.sleep(2)
    sys.exit('[ajo] [error] cloud-init did not authorize the VM key after 300 s')


def ssh(a):
    command = [' '.join(a.command)] if a.command else ['/bin/sh -s']
    sys.exit(subprocess.run(ssh_args(VMS / a.name) + command).returncode)


def down(a):
    vm = VMS / a.name
    pid = alive(vm)
    if pid:
        poweroff = 'sudo -n poweroff' if json.loads((vm / 'control.json').read_text())['sudo'] else 'doas -n /sbin/poweroff'
        subprocess.run(ssh_args(vm) + [poweroff], stdin=subprocess.DEVNULL,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15)
        deadline = time.monotonic() + 30
        while alive(vm) and time.monotonic() < deadline:
            time.sleep(0.5)
        if alive(vm):
            os.kill(pid, signal.SIGKILL)
    if vm.parent == VMS and vm.is_dir() and not vm.is_symlink():
        shutil.rmtree(vm)
    print(f'[ajo] {a.name} removed')


def metadata(a):
    # Runs once per guest connection as QEMU's guestfwd command: stdin and stdout are the socket.
    values = json.loads((Path(a.vm) / 'metadata.json').read_text())
    line = sys.stdin.buffer.readline(8192).decode('ascii', 'replace').split()
    body, status = (values[line[1]], '200 OK') if len(line) > 1 and line[1] in values else ('not found\n', '404 Not Found')
    data = body.encode()
    sys.stdout.buffer.write(f'HTTP/1.0 {status}\r\nContent-Type: text/plain\r\nContent-Length: {len(data)}\r\n'
                            f'Connection: close\r\n\r\n'.encode() + data)


def listing(_):
    for vm in sorted(VMS.glob('*')) if VMS.exists() else []:
        print(vm.name, 'running' if alive(vm) else 'stopped')


p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
sub = p.add_subparsers(required=True)
u = sub.add_parser('up'); u.set_defaults(run=up)
u.add_argument('name'); u.add_argument('image')
u.add_argument('--ram', type=int, default=1024); u.add_argument('--cpus', type=int, default=2)
u.add_argument('--disk', default='4G'); u.add_argument('--user', default='ajo-ops')
u.add_argument('--hostname', help='the guest host name (default: NAME)')
u.add_argument('--forward', action='append', default=[], metavar='HOST:GUEST')
u.add_argument('--net', action='store_true', help='allow outbound network (a builder VM installing packages)')
u.add_argument('--nocloud', action='store_true', help='a cloud image: seed cloud-init NoCloud data, pin the key from loopback')
u.add_argument('--doas', action='store_true', help='with --nocloud: create USER with password-less doas (Alpine)')
s = sub.add_parser('ssh'); s.set_defaults(run=ssh); s.add_argument('name'); s.add_argument('command', nargs='*')
d = sub.add_parser('down'); d.set_defaults(run=down); d.add_argument('name')
m = sub.add_parser('metadata'); m.set_defaults(run=metadata); m.add_argument('vm')
sub.add_parser('list').set_defaults(run=listing)
a = p.parse_args()
a.run(a)
