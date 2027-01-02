"""Bounded Python calculator: parse and interpret a small Python subset, never eval/exec.

The worker has no user-controlled filesystem, imports, network, attributes or process APIs.
"""
import ast
import json
import math
import operator
import os
import statistics
import subprocess
import sys
import time
from pathlib import Path

SCHEMA={"type":"function","function":{"name":"execute_python","description":"Execute bounded Python for exact calculations, statistics and small datasets. Supports assignments, arithmetic, lists, dictionaries, for/if, comprehensions, print, math and statistics functions. No files, network, arbitrary imports, OS or shell. Return actual output, not imagined results.","parameters":{"type":"object","properties":{"code":{"type":"string"}},"required":["code"],"additionalProperties":False}}}
MAX_ITEMS=2000
MAX_STEPS=40000
MAX_OUTPUT=12000
MATH={n:getattr(math,n) for n in ("sqrt","sin","cos","tan","asin","acos","atan","atan2","log","log10","exp","ceil","floor","degrees","radians","hypot","isfinite","fabs")}
STATS={n:getattr(statistics,n) for n in ("mean","median","mode","stdev","pstdev","variance","pvariance")}
BUILTINS={n:f for n,f in (("abs",abs),("round",round),("min",min),("max",max),("sum",sum),("len",len),("sorted",sorted),("int",int),("float",float),("bool",bool),("str",str),("list",list),("tuple",tuple),("enumerate",enumerate),("zip",zip),("range",range))}
BIN={ast.Add:operator.add,ast.Sub:operator.sub,ast.Mult:operator.mul,ast.Div:operator.truediv,ast.FloorDiv:operator.floordiv,ast.Mod:operator.mod,ast.Pow:operator.pow}
COMPARE={ast.Eq:operator.eq,ast.NotEq:operator.ne,ast.Lt:operator.lt,ast.LtE:operator.le,ast.Gt:operator.gt,ast.GtE:operator.ge,ast.In:lambda a,b:a in b,ast.NotIn:lambda a,b:a not in b}

def checked(x,depth=0,budget=None):
    if budget is None: budget=[12000]
    budget[0]-=1+ (len(x) if type(x) is str else 0)
    if budget[0]<0: raise ValueError("Aggregate value limit")
    if depth>8: raise ValueError("Nested value limit")
    if type(x) is int and x.bit_length()>256: raise ValueError("Integer limit")
    if type(x) is float and not math.isfinite(x): raise ValueError("Non-finite number")
    if type(x) in (str,list,tuple,dict) and len(x)>MAX_ITEMS: raise ValueError("Collection limit")
    if type(x) in (list,tuple):
        for v in x: checked(v,depth+1,budget)
    elif type(x) is dict:
        for k,v in x.items(): checked(k,depth+1,budget);checked(v,depth+1,budget)
    elif type(x) not in (int,float,str,bool,type(None)): raise ValueError("Unsupported value")
    return x

class Interpreter:
    def __init__(self):
        self.vars={"pi":math.pi,"e":math.e}
        self.modules=set();self.steps=0;self.output=[];self.last=None
    def tick(self):
        self.steps+=1
        if self.steps>MAX_STEPS: raise ValueError("Computation limit")
    def assign(self,target,value):
        self.tick()
        if isinstance(target,ast.Name) and target.id.isidentifier() and not target.id.startswith("_") and target.id not in BUILTINS and target.id not in ("math","statistics","print"):
            self.vars[target.id]=checked(value)
        elif isinstance(target,(ast.Tuple,ast.List)) and type(value) in (list,tuple) and len(target.elts)==len(value):
            for t,v in zip(target.elts,value):self.assign(t,v)
        else: raise ValueError("Unsupported assignment")
    def binary(self,op,a,b):
        if type(op) not in BIN: raise ValueError("Unsupported operator")
        if isinstance(op,ast.Pow) and (type(b) not in (int,float) or abs(b)>100): raise ValueError("Exponent limit")
        if isinstance(op,ast.Mult):
            for seq,n in ((a,b),(b,a)):
                if type(seq) in (str,list,tuple) and type(n) is int and len(seq)*max(0,n)>MAX_ITEMS: raise ValueError("Collection limit")
        if isinstance(op,ast.Mod) and type(a) is str: raise ValueError("String formatting not supported")
        return checked(BIN[type(op)](a,b))
    def call(self,n):
        if n.keywords or len(n.args)>10: raise ValueError("Unsupported call arguments")
        args=[self.expr(a) for a in n.args]
        name=n.func.id if isinstance(n.func,ast.Name) else None
        if name=="print":
            line=" ".join(str(a) for a in args)
            if sum(len(x) for x in self.output)+len(line)>MAX_OUTPUT: raise ValueError("Output limit")
            self.output.append(line);return None
        if name in BUILTINS:
            if name=="range":
                r=range(*args)
                if len(r)>MAX_ITEMS: raise ValueError("Range limit")
                return list(r)
            if name in ("enumerate","zip"): return checked(list(BUILTINS[name](*args)))
            return checked(BUILTINS[name](*args))
        if isinstance(n.func,ast.Attribute) and isinstance(n.func.value,ast.Name):
            module=n.func.value.id
            allowed=MATH if module=="math" else STATS if module=="statistics" else {}
            if module in self.modules and n.func.attr in allowed: return checked(allowed[n.func.attr](*args))
        raise ValueError("Function is not allowed")
    def expr(self,n):
        self.tick()
        if isinstance(n,ast.Constant): return checked(n.value)
        if isinstance(n,ast.Name) and n.id in self.vars: return self.vars[n.id]
        if isinstance(n,(ast.List,ast.Tuple)):
            values=[self.expr(x) for x in n.elts];return checked(values if isinstance(n,ast.List) else tuple(values))
        if isinstance(n,ast.Dict): return checked({self.expr(k):self.expr(v) for k,v in zip(n.keys,n.values)})
        if isinstance(n,ast.BinOp):return self.binary(n.op,self.expr(n.left),self.expr(n.right))
        if isinstance(n,ast.UnaryOp):
            x=self.expr(n.operand)
            for k,f in ((ast.UAdd,operator.pos),(ast.USub,operator.neg),(ast.Not,operator.not_)):
                if isinstance(n.op,k): return checked(f(x))
        if isinstance(n,ast.Compare):
            a=self.expr(n.left)
            for op,right in zip(n.ops,n.comparators):
                b=self.expr(right)
                if type(op) not in COMPARE:raise ValueError("Unsupported comparison")
                if not COMPARE[type(op)](a,b): return False
                a=b
            return True
        if isinstance(n,ast.BoolOp):
            result=None
            for v in n.values:
                result=self.expr(v)
                if isinstance(n.op,ast.And) and not result or isinstance(n.op,ast.Or) and result:break
            return result
        if isinstance(n,ast.IfExp): return self.expr(n.body if self.expr(n.test) else n.orelse)
        if isinstance(n,ast.Subscript):
            a=self.expr(n.value)
            if isinstance(n.slice,ast.Slice):
                key=slice(*(self.expr(x) if x else None for x in (n.slice.lower,n.slice.upper,n.slice.step)))
            else:key=self.expr(n.slice)
            return checked(a[key])
        if isinstance(n,ast.Call):return self.call(n)
        if isinstance(n,ast.Attribute) and isinstance(n.value,ast.Name) and n.value.id=="math" and "math" in self.modules and n.attr in ("pi","e","tau"):return getattr(math,n.attr)
        if isinstance(n,ast.ListComp) and len(n.generators)==1 and not n.generators[0].is_async:
            out=[];g=n.generators[0]; old=dict(self.vars)
            try:
                for v in self.expr(g.iter):
                    self.assign(g.target,v)
                    if all(self.expr(x) for x in g.ifs):out.append(self.expr(n.elt))
                    if len(out)>MAX_ITEMS:raise ValueError("Collection limit")
                return checked(out)
            finally:self.vars=old
        raise ValueError("Unsupported Python expression")
    def statements(self,nodes):
        for n in nodes:
            self.tick()
            if isinstance(n,ast.Import):
                for a in n.names:
                    if a.name not in ("math","statistics") or a.asname:raise ValueError("Only math and statistics imports are allowed")
                    self.modules.add(a.name)
            elif isinstance(n,ast.Assign) and len(n.targets)==1:self.assign(n.targets[0],self.expr(n.value))
            elif isinstance(n,ast.AugAssign):self.assign(n.target,self.binary(n.op,self.expr(n.target),self.expr(n.value)))
            elif isinstance(n,ast.Expr):self.last=self.expr(n.value)
            elif isinstance(n,ast.If):self.statements(n.body if self.expr(n.test) else n.orelse)
            elif isinstance(n,ast.For) and not n.orelse:
                for v in self.expr(n.iter):self.assign(n.target,v);self.statements(n.body)
            else: raise ValueError("Unsupported Python statement")
    def run(self,code):
        if not isinstance(code,str) or not code.strip() or len(code)>10000:raise ValueError("Code length limit")
        tree=ast.parse(code,mode="exec")
        if sum(1 for _ in ast.walk(tree))>1800:raise ValueError("Code complexity limit")
        self.statements(tree.body)
        result={"output":"\n".join(self.output),"result":self.last}
        if len(json.dumps(result,ensure_ascii=False))>MAX_OUTPUT:raise ValueError("Output limit")
        return result

def execute(args,cancel):
    if not isinstance(args,dict) or set(args)!={"code"} or not isinstance(args["code"],str) or len(args["code"])>10000:raise ValueError("Invalid Python code")
    if cancel.is_set():raise InterruptedError()
    env={k:os.environ[k] for k in ("SystemRoot","WINDIR") if k in os.environ}
    proc=subprocess.Popen([sys.executable,"-I","-B",str(Path(__file__).resolve())],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,env=env,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
    deadline=time.monotonic()+5
    try:
        payload=json.dumps(args,ensure_ascii=True).encode()
        while True:
            if cancel.is_set():raise InterruptedError()
            if time.monotonic()>deadline:raise RuntimeError("Python computation timed out")
            try:
                out,_=proc.communicate(payload,timeout=.15)
                break
            except subprocess.TimeoutExpired:payload=None
        if proc.returncode or len(out)>MAX_OUTPUT*4:raise RuntimeError("Python worker failed")
        result=json.loads(out)
        return result
    finally:
        if proc.poll() is None:proc.kill();proc.communicate()

if __name__=="__main__":
    try: result=Interpreter().run(json.loads(sys.stdin.buffer.read(130000))["code"])
    except (ValueError,TypeError,SyntaxError,ArithmeticError,KeyError,IndexError,RecursionError) as e:
        result={"error":str(e)[:200] or "Invalid calculation"}
    print(json.dumps(result,ensure_ascii=True))
