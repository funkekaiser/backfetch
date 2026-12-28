"""Makes the folder quick-repository: an empty restic repository that opens in milliseconds.

restic spends half a second per command on turning the password into a key, on purpose. The tests with
hundreds of backups cannot wait for that. This takes a new repository with the password "test-password"
and encrypts its master key again, with the cheapest settings that restic accepts: once for the same password
and once for one that looks like a recovery key.

    python3 make-quick-repository.py <new repository> <folder to create>
"""
import base64, hashlib, json, os, pathlib, shutil, subprocess, sys

PASSWORD = b"test-password"
LETTERS = b"test" * 10
RECOVERY_KEY = b"-".join(LETTERS[i : i + 5] for i in range(0, 40, 5))


def aes(mode, key, data, iv=None):
    command = ["openssl", "enc", "-e", f"-aes-{len(key) * 8}-{mode}", "-K", key.hex(), "-nopad"]
    return subprocess.run(
        command + (["-iv", iv.hex()] if iv else []), input=data, capture_output=True, check=True
    ).stdout


def keys(password, kdf):
    salt = base64.b64decode(kdf["salt"])
    key = hashlib.scrypt(
        password, salt=salt, n=kdf["N"], r=kdf["r"], p=kdf["p"], maxmem=2**30, dklen=64)
    return key[:32], key[32:48], key[48:]


def mac(k, r, nonce, data):  # Poly1305-AES
    r = int.from_bytes(r, "little") & 0x0FFFFFFC0FFFFFFC0FFFFFFC0FFFFFFF
    total = 0
    for i in range(0, len(data), 16):
        total = (total + int.from_bytes(data[i : i + 16] + b"\1", "little")) * r % (2**130 - 5)
    pad = int.from_bytes(aes("ecb", k, nonce), "little")
    return ((total + pad) % 2**128).to_bytes(16, "little")


source, target = map(pathlib.Path, sys.argv[1:])
[file] = (source / "keys").iterdir()
key = json.loads(file.read_text())
encryption, k, r = keys(PASSWORD, key)
sealed = base64.b64decode(key["data"])
nonce, secret, tag = sealed[:16], sealed[16:-16], sealed[-16:]
assert mac(k, r, nonce, secret) == tag
master = aes("ctr", encryption, secret, nonce)

(target / "keys").mkdir(parents=True)
for password in [PASSWORD, RECOVERY_KEY]:
    key |= {"username": "test", "hostname": "test", "N": 2, "r": 1, "p": 1}
    encryption, k, r = keys(password, key)
    nonce = os.urandom(16)
    secret = aes("ctr", encryption, master, nonce)
    key["data"] = base64.b64encode(nonce + secret + mac(k, r, nonce, secret)).decode()
    text = json.dumps(key).encode()
    (target / "keys" / hashlib.sha256(text).hexdigest()).write_bytes(text)
shutil.copy(source / "config", target / "config")
