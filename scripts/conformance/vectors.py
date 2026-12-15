import json, random, xxtea
from Crypto.Cipher import AES
random.seed(7)
rb = lambda n: bytes(random.getrandbits(8) for _ in range(n))
key = rb(16); out = {"key": key.hex(), "xxtea": [], "aes": []}
for n in [8, 12, 64, 256, 512]:
    d = rb(n); rounds = int(1 + 52 / (n / 4))
    out["xxtea"].append({"plain": d.hex(), "rounds": rounds,
                         "cipher": xxtea.encrypt(d, key, padding=False, rounds=rounds).hex()})
iv = rb(16); out["iv"] = iv.hex()
for n in [16, 64, 512]:
    d = rb(n); out["aes"].append({"plain": d.hex(), "cipher": AES.new(key, AES.MODE_CBC, iv).encrypt(d).hex()})
print(json.dumps(out, indent=1))
