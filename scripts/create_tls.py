"""Create or explicitly renew a pinned TLS certificate with local and remote SANs."""
import argparse
import datetime
import ipaddress
import os
from pathlib import Path
import tempfile
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID, ExtendedKeyUsageOID


def san_value(host):
    try:
        return x509.IPAddress(ipaddress.ip_address(host))
    except ValueError:
        if not host or any(c in host for c in "/:@* \t\r\n"):
            raise ValueError("Expected an IP address or DNS hostname, without a URL or port")
        return x509.DNSName(host.encode("idna").decode("ascii"))


def issue_certificate(host, directory, additional=(), renew=False):
    root = Path(directory)
    root.mkdir(parents=True, exist_ok=True)
    keyfile, certfile = root / "host.key", root / "host.pem"
    names = [san_value(value) for value in dict.fromkeys([host, *additional])]
    if renew:
        if not keyfile.is_file() or not certfile.is_file():
            raise ValueError("Existing host.key and host.pem are required for renewal")
        key = serialization.load_pem_private_key(keyfile.read_bytes(), password=None)
        old = x509.load_pem_x509_certificate(certfile.read_bytes())
        if old.public_key().public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo) != key.public_key().public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo):
            raise ValueError("Current certificate does not match host.key")
        # Retain all existing SANs so that renewal never breaks another paired route.
        try:
            previous_names = list(old.extensions.get_extension_for_class(x509.SubjectAlternativeName).value)
        except x509.ExtensionNotFound:
            previous_names = []
        for entry in previous_names:
            if entry not in names:
                names.append(entry)
        if all(entry in previous_names for entry in names) and old.not_valid_after_utc > datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(days=30):
            return certfile, old, None
    else:
        if keyfile.exists() or certfile.exists():
            raise ValueError("Refusing to overwrite certificate without --renew")
        key = ec.generate_private_key(ec.SECP256R1())
        old = None
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, host)])
    now = datetime.datetime.now(datetime.timezone.utc)
    cert = (x509.CertificateBuilder()
        .subject_name(name).issuer_name(name).public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now-datetime.timedelta(minutes=5))
        .not_valid_after(now+datetime.timedelta(days=365))
        .add_extension(x509.SubjectAlternativeName(names), False)
        .add_extension(x509.BasicConstraints(ca=False,path_length=None),True)
        .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]),False)
        .sign(key,hashes.SHA256()))
    backup = None
    if renew:
        backup = root / ("host.pem.backup-" + old.fingerprint(hashes.SHA256()).hex()[:16])
        if not backup.exists():
            with backup.open("xb") as f:
                f.write(certfile.read_bytes())
        # Atomic replacement preserves the existing private key.
        with tempfile.NamedTemporaryFile(dir=root, prefix="host-", suffix=".pem.tmp", delete=False) as f:
            temp = Path(f.name)
            f.write(cert.public_bytes(serialization.Encoding.PEM))
        try:
            os.replace(temp,certfile)
        finally:
            if temp.exists():
                temp.unlink()
    else:
        with keyfile.open("xb") as f:
            f.write(key.private_bytes(serialization.Encoding.PEM,serialization.PrivateFormat.PKCS8,serialization.NoEncryption()))
        with certfile.open("xb") as f:
            f.write(cert.public_bytes(serialization.Encoding.PEM))
    return certfile, cert, backup


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("host")
    p.add_argument("directory")
    p.add_argument("--san", action="append",default=[],help="Additional IP/hostname; repeat as needed")
    p.add_argument("--renew", action="store_true",help="Keep the private key; replace certificate and retain a backup. Pair devices again if fingerprint changes.")
    args=p.parse_args()
    try:
        path, cert, backup=issue_certificate(args.host,args.directory,args.san,args.renew)
    except (ValueError,OSError) as e:
        p.exit(1,str(e)+"\n")
    print(path)
    print("SHA256:",cert.fingerprint(hashes.SHA256()).hex())
    print("SAN:",", ".join(str(entry.value) for entry in cert.extensions.get_extension_for_class(x509.SubjectAlternativeName).value))
    if backup:
        print("Previous certificate saved:",backup)
        print("Restart Host and generate a new invitation to pair with the new fingerprint. Database and private key are unchanged.")


if __name__ == "__main__":
    main()
