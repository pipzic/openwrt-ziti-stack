"""Minimal jsonfilter for tests/guard.sh: the expression subset ziti-boot-guard uses.

  jsonfilter.py [-i FILE] -e EXPR [-e EXPR ...]   (standard input without -i)

EXPR: @ followed by .name, ["name"], [*] and [@.name=VALUE] steps, where name may be a
dotted path (Permissions.Dial) and VALUE is "text", true, false or a number. Prints one
match per line (strings raw, booleans as true/false, objects as JSON) and exits 1 when
nothing matched, like OpenWrt's tool.
"""
import json
import re
import sys

STEP = re.compile(r'''\.([A-Za-z0-9_]+)|\["([^"]*)"\]|\[(\*)\]|\[@\.([A-Za-z0-9_.]+)=("[^"]*"|true|false|-?[0-9]+)\]''')


def literal(text):
    return json.loads(text)


def at_path(item, path):
    for part in path.split('.'):
        if not isinstance(item, dict) or part not in item:
            return None, False
        item = item[part]
    return item, True


def evaluate(doc, expr):
    if not expr.startswith('@'):
        raise ValueError('bad expression: ' + expr)
    current = [doc]
    pos = 1
    while pos < len(expr):
        m = STEP.match(expr, pos)
        if not m:
            raise ValueError('bad expression at %d: %s' % (pos, expr))
        pos = m.end()
        name = m.group(1) or m.group(2)
        nxt = []
        for v in current:
            if name is not None:
                if isinstance(v, dict) and name in v:
                    nxt.append(v[name])
            elif m.group(3):
                if isinstance(v, list):
                    nxt.extend(v)
                elif isinstance(v, dict):
                    nxt.extend(v.values())
            else:
                items = v if isinstance(v, list) else list(v.values()) if isinstance(v, dict) else []
                want = literal(m.group(5))
                for i in items:
                    got, found = at_path(i, m.group(4))
                    if found and got == want:
                        nxt.append(i)
        current = nxt
    return current


def main(argv):
    path = None
    exprs = []
    i = 0
    while i < len(argv):
        if argv[i] == '-i':
            path = argv[i + 1]
        elif argv[i] == '-e':
            exprs.append(argv[i + 1])
        i += 2
    try:
        if path is None:
            doc = json.load(sys.stdin)
        else:
            with open(path) as f:
                doc = json.load(f)
    except (OSError, ValueError, TypeError):
        return 1
    found = False
    for expr in exprs:
        for v in evaluate(doc, expr):
            found = True
            if isinstance(v, bool):
                print('true' if v else 'false')
            elif isinstance(v, (dict, list)):
                print(json.dumps(v))
            else:
                print(v)
    return 0 if found else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
