"""Generate a self-signed certificate for explicit QR fingerprint pairing."""
import argparse,ipaddress,datetime
from pathlib import Path
from cryptography import x509
from cryptography.hazmat.primitives import hashes,serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID
p=argparse.ArgumentParser();p.add_argument("host");p.add_argument("directory");args=p.parse_args()
root=Path(args.directory);root.mkdir(parents=True,exist_ok=True)
keyfile=root/"host.key";certfile=root/"host.pem"
if keyfile.exists() or certfile.exists():raise SystemExit("Refusing to overwrite certificate")
key=ec.generate_private_key(ec.SECP256R1())
name=x509.Name([x509.NameAttribute(NameOID.COMMON_NAME,args.host)])
try:san=x509.IPAddress(ipaddress.ip_address(args.host))
except ValueError:san=x509.DNSName(args.host)
now=datetime.datetime.now(datetime.timezone.utc)
cert=x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key()).serial_number(x509.random_serial_number()).not_valid_before(now-datetime.timedelta(minutes=5)).not_valid_after(now+datetime.timedelta(days=365)).add_extension(x509.SubjectAlternativeName([san]),False).sign(key,hashes.SHA256())
with keyfile.open("xb") as f:f.write(key.private_bytes(serialization.Encoding.PEM,serialization.PrivateFormat.PKCS8,serialization.NoEncryption()))
with certfile.open("xb") as f:f.write(cert.public_bytes(serialization.Encoding.PEM))
print(certfile)
