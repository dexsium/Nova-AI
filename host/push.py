"""Optional APNs delivery. No credentials or notification content in logs."""
import os,json,time,base64
def enabled():
    return all(os.environ.get(k) for k in ("NOVA_APNS_TEAM","NOVA_APNS_KEY_ID","NOVA_APNS_KEY_FILE","NOVA_APNS_TOPIC"))
def send(token,job,event):
    if not enabled(): return None
    import httpx
    from cryptography.hazmat.primitives import serialization,hashes
    from cryptography.hazmat.primitives.asymmetric import ec,utils
    import pathlib
    enc=lambda b:base64.urlsafe_b64encode(b).rstrip(b"=")
    header=enc(json.dumps({"alg":"ES256","kid":os.environ["NOVA_APNS_KEY_ID"]}).encode())
    claims=enc(json.dumps({"iss":os.environ["NOVA_APNS_TEAM"],"iat":int(time.time())}).encode())
    unsigned=header+b"."+claims
    key=serialization.load_pem_private_key(pathlib.Path(os.environ["NOVA_APNS_KEY_FILE"]).read_bytes(),password=None)
    r,s=utils.decode_dss_signature(key.sign(unsigned,ec.ECDSA(hashes.SHA256())))
    jwt=(unsigned+b"."+enc(r.to_bytes(32,"big")+s.to_bytes(32,"big"))).decode()
    title={"completed":"Задание завершено","needs_review":"Задание требует проверки","failed":"Ошибка задания","waiting":"Требуется подтверждение","cancelled":"Задание остановлено","length":"Достигнут лимит генерации"}.get(event,"Nova AI")
    domain="api.sandbox.push.apple.com" if os.environ.get("NOVA_APNS_SANDBOX","1")=="1" else "api.push.apple.com"
    with httpx.Client(http2=True,timeout=10,trust_env=False) as client:
        response=client.post("https://"+domain+"/3/device/"+token,headers={"authorization":"bearer "+jwt,"apns-topic":os.environ["NOVA_APNS_TOPIC"],"apns-push-type":"alert"},json={"aps":{"alert":{"title":title,"body":"Откройте Nova AI для просмотра."},"sound":"default"},"job_id":job})
        return response.status_code
