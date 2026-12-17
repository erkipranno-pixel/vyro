"""Lists bundled packages the helper can never import, by following every import statement
(including ones inside functions) from vyro_helper.py through the files it can reach.

    dist/VYRO.app/Contents/Resources/python/bin/python3 -I scripts/unused-packages.py dist/VYRO.app

With --check it instead fails if any reachable file imports a missing module when it loads
(outside functions and `try` blocks), which would break the helper after packages are left out.
"""
import ast
import os
import sys
from importlib import metadata

app = [a for a in sys.argv[1:] if not a.startswith("--")][0]
helper = os.path.join(app, "Contents/Resources/helper")
site = os.path.join(app, "Contents/Resources/python/lib/python3.12/site-packages")
roots = [helper, site]


def locate(module):
    parts = module.split(".")
    for root in roots:
        base = os.path.join(root, *parts)
        for candidate in (base + ".py", os.path.join(base, "__init__.py")):
            if os.path.isfile(candidate):
                return candidate
        if os.path.isdir(base):  # namespace package
            return base
        folder, name = os.path.split(base)
        if os.path.isdir(folder):  # compiled extension module, e.g. lzss.cpython-312-darwin.so
            for entry in os.listdir(folder):
                if entry.startswith(name + ".") and entry.endswith(".so"):
                    return os.path.join(folder, entry)
    return None


import importlib.util

check = "--check" in sys.argv
stdlib = set(sys.stdlib_module_names)
problems = []


def load_time_imports(tree):
    """Imports that run when the module loads: module body, class bodies, if-blocks; not
    functions or try blocks, which handle a missing module themselves."""
    stack = list(tree.body)
    while stack:
        node = stack.pop()
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Try)):
            continue
        if isinstance(node, (ast.Import, ast.ImportFrom)):
            yield node
        elif isinstance(node, ast.If) and not (isinstance(node.test, ast.Name) and node.test.id == "TYPE_CHECKING") \
                and not (isinstance(node.test, ast.Attribute) and node.test.attr == "TYPE_CHECKING"):
            stack.extend(node.body + node.orelse)
        elif isinstance(node, (ast.ClassDef, ast.With)):
            stack.extend(node.body)


# Optional imports other libraries make at load time, guarded in ways this scan can't see
# (platform or version checks, flags). They were missing before VYRO left anything out.
KNOWN_OPTIONAL = {
    "imp",            # cffi's legacy verifier, never used on Python 3.12
    "lzfse",          # pyimg4 uses it only off macOS
    "win32security",  # pymobiledevice3 on Windows
    "simplejson",     # requests, only if installed
    "annotationlib",  # typing_extensions on Python 3.14+
    "js", "pyodide",  # urllib3 in a browser
    "OpenSSL",        # urllib3's optional pyOpenSSL backend
    "h2",             # urllib3's optional HTTP/2 support
}


def exists(module):
    top = module.split(".")[0]
    return top in KNOWN_OPTIONAL or top in stdlib or top in sys.builtin_module_names or locate(top) is not None \
        or importlib.util.find_spec(top) is not None


seen, files, reached = set(), ["vyro_helper"], set()
while files:
    module = files.pop()
    if module in seen:
        continue
    seen.add(module)
    path = locate(module)
    if path is None:
        continue
    reached.add(module.split(".")[0])
    # Importing a.b.c runs a/__init__ and a/b/__init__ too.
    parents = module.split(".")
    for i in range(1, len(parents)):
        files.append(".".join(parents[:i]))
    if os.path.isdir(path) or path.endswith(".so"):
        continue
    package = module if path.endswith("__init__.py") else module.rpartition(".")[0]
    try:
        tree = ast.parse(open(path, "rb").read())
    except SyntaxError:
        continue
    if check:
        for node in load_time_imports(tree):
            if isinstance(node, ast.ImportFrom) and node.level:
                continue
            names = [a.name for a in node.names] if isinstance(node, ast.Import) else [node.module]
            problems.extend(f"{path.replace(site + '/', '')}:{node.lineno} imports {n}"
                            for n in names if n and not exists(n))
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            files.extend(alias.name for alias in node.names)
        elif isinstance(node, ast.ImportFrom):
            if node.level:
                base = package.split(".")
                base = base[: len(base) - node.level + 1]
                target = ".".join(base + ([node.module] if node.module else []))
            else:
                target = node.module
            files.append(target)
            files.extend(f"{target}.{alias.name}" for alias in node.names)

if check:
    for problem in sorted(set(problems)):
        print("missing:", problem)
    print(f"{len(seen)} modules checked, {len(set(problems))} load-time imports of missing modules")
    sys.exit(1 if problems else 0)

unused = []
for dist in metadata.distributions(path=[site]):
    tops = set()
    for f in dist.files or []:
        part = str(f).split("/")[0]
        if part.endswith((".dist-info", ".data")) or part in ("..", "__pycache__", "bin"):
            continue
        tops.add(part[:-3] if part.endswith(".py") else part.split(".")[0])
    if tops and not tops & reached:
        size = sum(os.path.getsize(os.path.join(site, str(f))) for f in dist.files
                   if os.path.isfile(os.path.join(site, str(f))))
        unused.append((size, dist.metadata["Name"]))
unused.sort(reverse=True)
print(f"# {len(unused)} packages unreachable from the helper, {sum(s for s, _ in unused) / 1e6:.0f} MB")
for size, name in unused:
    print(f"{name}  # {size / 1e6:.1f} MB")
