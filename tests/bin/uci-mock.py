"""A small stand-in for OpenWrt's uci, for tests/wifi.sh: files in a directory, staged changes in
delta directories, and the commands the Wi-Fi package uses.

  UCI_CONF    directory of the config files        UCI_SAVE   default directory of staged changes
  UCI_EVENTS  file that gets one line per commit    UCI_HOOK   program run as "HOOK commit <pkg>" first
  UCI_LOG     file that gets the command line of every call (batch input is not logged)

Commands: get set add_list delete commit changes show batch. Options: -q, -t DIR (an extra
directory of staged changes, where new changes are saved; a commit takes every directory
of the same package along, as the real tool does), -P DIR, -p DIR and -c DIR (taken, ignored).
Like the real tool "batch" goes on after a failed command.

"--netsim" is not a uci command: it works out what netifd would make of the committed files
(the bridge, the rules, the connected route, the access points of the package) and writes it
under $ZT/net, for the mocks of tests/wifi.sh. $ZT/no_protection: no rules. $ZT/ap_fail: names
of access points that do not come up ("all": none does).
"""
import os
import shlex
import shutil
import subprocess
import sys

CONF = os.environ.get('UCI_CONF', '/etc/config')
SAVE = os.environ.get('UCI_SAVE', '/tmp/.uci')


class Fail(Exception):
    pass


def load(pkg):
    path = os.path.join(CONF, pkg)
    if not os.path.exists(path):
        raise Fail('Entry not found')
    secs = []
    cur = None
    for raw in open(path):
        line = raw.strip()
        if not line or line.startswith('#'):
            continue
        parts = shlex.split(line)
        if parts[0] == 'config':
            cur = {'type': parts[1], 'name': parts[2] if len(parts) > 2 else None, 'opts': {}}
            secs.append(cur)
        elif parts[0] == 'option':
            cur['opts'][parts[1]] = parts[2] if len(parts) > 2 else ''
        elif parts[0] == 'list':
            v = cur['opts'].get(parts[1])
            if not isinstance(v, list):
                v = [] if v is None else [v]
            v.append(parts[2] if len(parts) > 2 else '')
            cur['opts'][parts[1]] = v
    return secs


def save(pkg, secs):
    out = []
    for s in secs:
        out.append("config %s%s" % (s['type'], " '%s'" % s['name'] if s['name'] else ''))
        for k, v in s['opts'].items():
            for item in (v if isinstance(v, list) else [v]):
                out.append("\t%s %s '%s'" % ('list' if isinstance(v, list) else 'option', k, item.replace("'", "'\\''")))
        out.append('')
    with open(os.path.join(CONF, pkg), 'w') as f:
        f.write('\n'.join(out) + '\n')


def find(secs, token):
    if token.startswith('@'):
        typ, idx = token[1:].rstrip(']').split('[')
        same = [s for s in secs if s['type'] == typ]
        try:
            return same[int(idx)]
        except IndexError:
            return None
    for s in secs:
        if s['name'] == token:
            return s
    return None


def delta_file(d, pkg):
    return os.path.join(d, pkg)


def read_delta(d, pkg):
    p = delta_file(d, pkg)
    if not os.path.exists(p):
        return []
    return [l.rstrip('\n').split('\t') for l in open(p) if l.strip()]


def apply_delta(secs, ops):
    for op in ops:
        kind = op[0]
        if kind == 'set_sec':
            s = find(secs, op[1])
            if s is None:
                secs.append({'type': op[2], 'name': op[1], 'opts': {}})
            else:
                s['type'] = op[2]
        elif kind == 'del_sec':
            s = find(secs, op[1])
            if s is not None:
                secs.remove(s)
        elif kind == 'set_opt':
            s = find(secs, op[1])
            if s is not None:
                s['opts'][op[2]] = op[3]
        elif kind == 'del_opt':
            s = find(secs, op[1])
            if s is not None:
                s['opts'].pop(op[2], None)
        elif kind == 'add_list':
            s = find(secs, op[1])
            if s is not None:
                v = s['opts'].get(op[2])
                if not isinstance(v, list):
                    v = [] if v is None else [v]
                v.append(op[3])
                s['opts'][op[2]] = v


class Ctx:
    def __init__(self, dirs):
        self.dirs = dirs

    def view(self, pkg):
        try:
            secs = load(pkg)
        except Fail:
            secs = []
            if not any(read_delta(d, pkg) for d in self.dirs):
                raise
        for d in self.dirs:
            apply_delta(secs, read_delta(d, pkg))
        return secs

    def log(self, pkg, *op):
        d = self.dirs[-1]
        os.makedirs(d, exist_ok=True)
        with open(delta_file(d, pkg), 'a') as f:
            f.write('\t'.join(op) + '\n')


def split_ref(ref):
    # pkg.sec[.opt][=value]
    value = None
    if '=' in ref:
        ref, value = ref.split('=', 1)
    parts = ref.split('.')
    pkg = parts[0]
    sec = parts[1] if len(parts) > 1 else None
    opt = parts[2] if len(parts) > 2 else None
    return pkg, sec, opt, value


def cmd_get(ctx, args):
    pkg, sec, opt, _ = split_ref(args[0])
    secs = ctx.view(pkg)
    if sec is None:
        raise Fail('Entry not found')
    s = find(secs, sec)
    if s is None:
        raise Fail('Entry not found')
    if opt is None:
        print(s['type'])
        return
    if opt not in s['opts']:
        raise Fail('Entry not found')
    v = s['opts'][opt]
    print(' '.join(v) if isinstance(v, list) else v)


def cmd_set(ctx, args):
    pkg, sec, opt, value = split_ref(args[0])
    secs = ctx.view(pkg)
    s = find(secs, sec)
    if opt is None:
        # set pkg.sec=type
        ctx.log(pkg, 'set_sec', sec, value)
        return
    if s is None:
        raise Fail('Entry not found')
    ctx.log(pkg, 'set_opt', sec, opt, value)


def cmd_add_list(ctx, args):
    pkg, sec, opt, value = split_ref(args[0])
    s = find(ctx.view(pkg), sec)
    if s is None:
        raise Fail('Entry not found')
    ctx.log(pkg, 'add_list', sec, opt, value)


def cmd_delete(ctx, args):
    pkg, sec, opt, _ = split_ref(args[0])
    s = find(ctx.view(pkg), sec)
    if s is None or (opt is not None and opt not in s['opts']):
        raise Fail('Entry not found')
    if opt is None:
        ctx.log(pkg, 'del_sec', sec)
    else:
        ctx.log(pkg, 'del_opt', sec, opt)


def changes_of(ctx, pkg):
    out = []
    for d in ctx.dirs:
        for op in read_delta(d, pkg):
            out.append((d, op))
    return out


def cmd_changes(ctx, args):
    pkgs = args or sorted({n for d in ctx.dirs if os.path.isdir(d) for n in os.listdir(d)})
    for pkg in pkgs:
        for _, op in changes_of(ctx, pkg):
            if op[0] == 'set_sec':
                print('%s.%s=%s' % (pkg, op[1], op[2]))
            elif op[0] == 'del_sec':
                print('-%s.%s' % (pkg, op[1]))
            elif op[0] == 'set_opt':
                print("%s.%s.%s='%s'" % (pkg, op[1], op[2], op[3]))
            elif op[0] == 'del_opt':
                print('-%s.%s.%s' % (pkg, op[1], op[2]))
            elif op[0] == 'add_list':
                print("%s.%s.%s+='%s'" % (pkg, op[1], op[2], op[3]))


def cmd_commit(ctx, args):
    for pkg in args:
        ops = changes_of(ctx, pkg)
        if not ops:
            continue
        hook = os.environ.get('UCI_HOOK')
        if hook:
            subprocess.call([hook, 'commit', pkg])
        events = os.environ.get('UCI_EVENTS')
        if events:
            with open(events, 'a') as f:
                f.write('uci commit %s\n' % pkg)
                if any(d == SAVE for d, _ in ops):
                    f.write('uci commit took the staged changes of the user: %s\n' % pkg)
        secs = ctx.view(pkg)
        save(pkg, secs)
        for d in ctx.dirs:
            p = delta_file(d, pkg)
            if os.path.exists(p):
                os.remove(p)


def cmd_show(ctx, args):
    for pkg in args:
        secs = ctx.view(pkg)
        count = {}
        for s in secs:
            i = count.get(s['type'], 0)
            count[s['type']] = i + 1
            name = s['name'] or '@%s[%d]' % (s['type'], i)
            print('%s.%s=%s' % (pkg, name, s['type']))
            for k, v in s['opts'].items():
                vals = v if isinstance(v, list) else [v]
                print("%s.%s.%s=%s" % (pkg, name, k, ' '.join("'%s'" % x.replace("'", "'\\''") for x in vals)))


COMMANDS = {'get': cmd_get, 'set': cmd_set, 'add_list': cmd_add_list, 'delete': cmd_delete,
            'changes': cmd_changes, 'commit': cmd_commit, 'show': cmd_show}


def run(ctx, argv):
    if not argv or argv[0] not in COMMANDS:
        raise Fail('Invalid command')
    COMMANDS[argv[0]](ctx, argv[1:])


def netsim():
    zt = os.environ['ZT']
    n = os.path.join(zt, 'net')

    def lines(path):
        return [l.rstrip('\n') for l in open(path)] if os.path.exists(path) else []

    def put(name, items):
        with open(os.path.join(n, name), 'w') as f:
            f.write(''.join(i + '\n' for i in items))

    routes = [l for l in lines(os.path.join(n, 'routes')) if 'dev br-ziti_wifi' not in l]
    links = [l for l in lines(os.path.join(n, 'links')) if l != 'br-ziti_wifi']
    rules4, rules6 = [], []
    nets = load('network')
    iface = find(nets, 'ziti_wifi')
    if iface is not None and iface['type'] == 'interface':
        links.append('br-ziti_wifi')
        ip = iface['opts'].get('ipaddr')
        route = find(nets, 'ziti_wifi_route')
        if route is not None:
            target = route['opts'].get('target')
            routes.append('main %s dev br-ziti_wifi proto kernel scope link src %s' % (target, ip))
            routes.append('1910 %s dev br-ziti_wifi scope link' % target)
        if not os.path.exists(os.path.join(zt, 'no_protection')):
            for r in nets:
                if r['type'] not in ('rule', 'rule6'):
                    continue
                o = r['opts']
                line = '%s: from %s' % (o.get('priority'), o.get('src', 'all'))
                if 'in' in o:
                    line += ' iif br-%s' % o['in']
                if 'lookup' in o:
                    line += ' lookup %s' % o['lookup']
                if 'action' in o:
                    line += ' %s' % o['action']
                (rules6 if r['type'] == 'rule6' else rules4).append(line)
    fail = lines(os.path.join(zt, 'ap_fail'))
    aps = []
    sysnet = os.path.join(zt, 'sysnet')
    shutil.rmtree(sysnet, ignore_errors=True)
    for s in load('wireless'):
        name = s['name'] or ''
        if s['type'] != 'wifi-iface' or not name.startswith('ziti_wifi_'):
            continue
        if s['opts'].get('disabled') == '1':
            continue
        # An access point that hostapd refuses, or that listens for radar, is an interface
        # that is down.
        up = 'all' not in fail and name not in fail
        os.makedirs(os.path.join(sysnet, name))
        with open(os.path.join(sysnet, name, 'operstate'), 'w') as f:
            f.write('up\n' if up else 'down\n')
        if up:
            aps.append(name)
    put('routes', routes)
    put('links', links)
    put('rules4', rules4)
    put('rules6', rules6)
    put('aps', aps)
    return 0


def main():
    argv = sys.argv[1:]
    if argv and argv[0] == '--netsim':
        return netsim()
    log = os.environ.get('UCI_LOG')
    if log:
        with open(log, 'a') as f:
            f.write('uci ' + ' '.join(argv) + '\n')
    dirs = [SAVE]
    extra = []
    quiet = False
    while argv and argv[0].startswith('-') and len(argv[0]) == 2:
        o = argv.pop(0)
        if o == '-q':
            quiet = True
        elif o == '-t':
            extra.append(argv.pop(0))
        elif o in ('-P', '-p', '-c'):
            argv.pop(0)
    ctx = Ctx(dirs + extra)
    try:
        if argv and argv[0] == 'batch':
            rc = 0
            for line in sys.stdin:
                parts = shlex.split(line)
                if not parts:
                    continue
                try:
                    run(ctx, parts)
                except Fail as e:
                    rc = 1
                    if not quiet:
                        sys.stderr.write('uci: %s\n' % e)
            return rc
        run(ctx, argv)
    except Fail as e:
        if not quiet:
            sys.stderr.write('uci: %s\n' % e)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
