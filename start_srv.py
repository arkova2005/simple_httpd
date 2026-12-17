import subprocess, os, time
proc = subprocess.Popen(
    ['su', '-l', 'arkova', '-c', 'cd /home/arkova/simple_httpd && opam exec --switch=5.3.0 -- dune exec examples/caching.exe -- -p 8083'],
    stdout=open('/tmp/srv_out.log', 'w'),
    stderr=open('/tmp/srv_err.log', 'w'),
    preexec_fn=os.setsid
)
print('Server PID:', proc.pid)
time.sleep(1)
if proc.poll() is None:
    print('Server is running')
else:
    print('Server exited with code', proc.returncode)
    print('OUT:', open('/tmp/srv_out.log').read())
    print('ERR:', open('/tmp/srv_err.log').read())