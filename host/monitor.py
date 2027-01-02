import os,platform,subprocess,ctypes,time,shutil
START=time.monotonic()
class Memory(ctypes.Structure):
    _fields_=[("length",ctypes.c_ulong),("load",ctypes.c_ulong),*[ (n,ctypes.c_ulonglong) for n in ("total","available","page_total","page_available","virtual_total","virtual_available","extended")]]
def metrics():
    result={"computer":platform.node(),"os":platform.platform(),"cpu":platform.processor() or None,"cpu_percent":None,"ram_total":None,"ram_used":None,"cpu_temperature":None,"gpu":[],"disks":[],"uptime":int(time.monotonic()-START)}
    if os.name=="nt":
        m=Memory(); m.length=ctypes.sizeof(m)
        if ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(m)):
            result.update(ram_total=m.total,ram_used=m.total-m.available)
        try:
            r=subprocess.run(["powershell.exe","-NoProfile","-NonInteractive","-Command","(Get-CimInstance Win32_Processor | Select-Object -First 1 -ExpandProperty LoadPercentage)"],capture_output=True,timeout=4,text=True)
            if r.returncode==0: result["cpu_percent"]=float(r.stdout.strip())
        except (OSError,ValueError,subprocess.TimeoutExpired): pass
    # Fixed local drives only; do not query remote/mapped shares.
    if os.name=="nt":
        try:
            mask=ctypes.windll.kernel32.GetLogicalDrives()
            for i in range(26):
                if mask & (1<<i):
                    root=chr(65+i)+":\\"
                    if ctypes.windll.kernel32.GetDriveTypeW(ctypes.c_wchar_p(root)) != 3: continue
                    try:
                        usage=shutil.disk_usage(root)
                        result["disks"].append({"name":root,"total":usage.total,"used":usage.used,"free":usage.free})
                    except OSError: pass
        except (OSError,AttributeError): pass
    nvidia=shutil.which("nvidia-smi")
    if nvidia:
        try:
            r=subprocess.run([nvidia,"--query-gpu=name,utilization.gpu,temperature.gpu,memory.used,memory.total,clocks.gr,power.draw","--format=csv,noheader,nounits"],capture_output=True,timeout=4,text=True)
            if r.returncode==0:
                for line in r.stdout.splitlines():
                    fields=line.split(",")
                    def number(x):
                        try: return float(x.strip())
                        except ValueError: return None
                    if len(fields)==7: result["gpu"].append(dict(zip(("name","utilization","temperature","vram_used","vram_total","clock_mhz","power_w"),[fields[0].strip()]+[number(x) for x in fields[1:]])))
        except (OSError,subprocess.TimeoutExpired): pass
    return result

