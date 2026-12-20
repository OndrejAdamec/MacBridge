"""Check tracked files and release content before publishing. Report paths, never secrets."""
from pathlib import Path
import re
import subprocess
import sys
import zipfile

sensitive = re.compile(
    rb"-----BEGIN (?:[A-Z0-9 ]*PRIVATE KEY|OPENSSH)|(?:github_pat_|gh[pousr]_|sk-proj-|xox[baprs]-)[a-zA-Z0-9_-]{20,}|AKIA[A-Z0-9]{16}|"
    rb"/Use" rb"rs/[^/\s]+/|[A-Za-z]:\\Users\\|[\w.+-]+@(?:seznam\.cz|icloud\.com)|"
    rb"(?i:(?:password|api_key|access_token)\s*[:=]\s*[\"'][^\"']{8,})"
)
private = re.compile(r"(?i)(?:^|/)(?:\.env(?:\..*)?|[^/]+\.(?:p12|pfx|pem|key|keychain-db|mobileprovision))$")
errors = []

def check(name, data):
    if private.search(name) or sensitive.search(data) or sensitive.search(name.encode()):
        errors.append(name)

def archive(path):
    with zipfile.ZipFile(path) as z:
        for entry in z.infolist():
            check(entry.filename, z.read(entry))
        for name in ['Sparkle-LICENSE.txt', 'LICENSE.txt']:
            if z.read('MacBridge.app/Contents/Resources/' + name) != (Path('LICENSE') if name == 'LICENSE.txt' else Path('Resources', name)).read_bytes():
                errors.append(name)

if __name__ == '__main__':
    for raw in subprocess.check_output(['git', 'ls-files', '-z']).split(b'\0'):
        if raw:
            p = Path(raw.decode())
            if p.is_file():
                check(str(p), p.read_bytes())
    for name in sys.argv[1:]:
        archive(name)
    if errors:
        sys.exit('Zkontrolujte citlivá data nebo licence: ' + ', '.join(errors))
    print('Kontrola cest, klíčů a licencí prošla.')
