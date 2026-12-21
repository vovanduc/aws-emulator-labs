"""Reports what the emulator's Lambda really runs. Deployed by ./probe/run.sh."""
import os
import platform
import sys
import time

START = time.time()
SECRET = {"AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_SESSION_TOKEN", "AWS_LAMBDA_METADATA_TOKEN"}  # keep keys out of the log


def safe(fn):
    try:
        return fn()
    except Exception as e:  # a probe must report failures, not hide them
        return f"{type(e).__name__}: {e}"


def boto3_info():
    import boto3
    return {"version": boto3.__version__, "file": boto3.__file__, "public_names": [n for n in dir(boto3) if not n.startswith("_")]}


def can_import(name):
    try:
        __import__(name)
        return sys.modules[name].__file__
    except Exception as e:
        return f"{type(e).__name__}: {e}"


def handler(event, context):
    return {
        "sys.version": sys.version,
        "sys.version_info": list(sys.version_info),
        "sys.executable": sys.executable,
        "sys.implementation": sys.implementation.name,
        "sys.platform": sys.platform,
        "sys.path": sys.path,
        "platform.machine": safe(platform.machine),
        "platform.system": safe(platform.system),
        "platform.python_implementation": safe(platform.python_implementation),
        "platform.platform": safe(platform.platform),
        "os.uname": safe(lambda: list(os.uname())),
        "os.getuid": safe(os.getuid),
        "os.getcwd": safe(os.getcwd),
        "os.listdir('/')": safe(lambda: sorted(os.listdir("/"))),
        "os.listdir('/var/task')": safe(lambda: sorted(os.listdir("/var/task"))),
        "open('/etc/passwd')": safe(lambda: open("/etc/passwd").read(40)),
        "boto3": safe(boto3_info),
        "os.listdir('/var/runtime')": safe(lambda: sorted(os.listdir("/var/runtime"))),
        "import": {m: can_import(m) for m in ("boto3", "botocore", "requests", "urllib3", "json", "numpy")},
        "module_age_s": round(time.time() - START, 3),
        "env": {k: v for k, v in sorted(os.environ.items()) if k.startswith(("AWS_", "LAMBDA_", "_HANDLER", "TABLE_")) and k not in SECRET},
        "context": {"function_name": context.function_name, "memory": context.memory_limit_in_mb, "arn": context.invoked_function_arn},
    }
