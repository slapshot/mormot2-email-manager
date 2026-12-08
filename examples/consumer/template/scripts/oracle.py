#!/usr/bin/env python3
"""Independent wire/SQLite oracle. Only ephemeral localhost and synthetic data."""
import base64
from contextlib import closing
from email import policy
from email.parser import BytesParser
import os
from pathlib import Path
import selectors
import signal
import socket
import sqlite3
import ssl
import subprocess
import sys
import tempfile
import threading
import time

BIN, E, ROOT, TEMPLATES = (Path(x).resolve() for x in sys.argv[1:5])

def require(ok, message):
    if not ok:
        raise AssertionError(message)

def inspect(path):
    with closing(sqlite3.connect(path.as_uri() + '?mode=ro', uri=True)) as db:
        require(db.execute('PRAGMA integrity_check').fetchall() == [('ok',)], 'integrity')
        require(not db.execute('PRAGMA foreign_key_check').fetchall(), 'foreign keys')
        return db.execute('''SELECT o.MessageId,o.State,o.AttemptNo,o.DueUtc,
          a.Outcome,a.Reason,a.ReplyCode,a.FinishedUtc,a.StartedUtc
          FROM MailOutbox o LEFT JOIN MailDeliveryAttempt a ON a.JobId=o.JobId
          ORDER BY o.MessageId,a.AttemptNo''').fetchall()

def command(mode, db, count=1, workers=1, tls='none', port=0, ca=''):
    return [str(BIN),mode,str(db),str(count),str(workers),tls,str(port),str(ca)]

def execute(name, args):
    heap=E/(name+'-heap.log')
    p=subprocess.run(args,cwd=ROOT,env={**os.environ,'HEAPTRC':'log='+str(heap)},
                     capture_output=True,text=True,timeout=90)
    output=p.stdout+p.stderr
    (E/(name+'.log')).write_text(output)
    require(p.returncode==0, f'{name} exit={p.returncode}')
    require('0 unfreed memory blocks' in heap.read_text(), name+' heap')
    require('fixture-password' not in output and 'fixture-user' not in output, 'secret output')
    require('CONSUMER_RESULT accepted=1' in output, name+' missing result')
    return output.strip()

def make_tls(root):
    def openssl(*args):
        subprocess.run(['openssl',*args],cwd=root,check=True,
                       stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=20)
    openssl('req','-x509','-newkey','rsa:2048','-nodes','-days','2','-subj','/CN=fixture CA',
            '-keyout','ca.key','-out','ca.pem','-addext','basicConstraints=critical,CA:TRUE')
    openssl('req','-newkey','rsa:2048','-nodes','-subj','/CN=localhost','-keyout','server.key','-out','server.csr')
    (root/'server.ext').write_text('basicConstraints=critical,CA:FALSE\nextendedKeyUsage=serverAuth\nsubjectAltName=DNS:localhost\n')
    openssl('x509','-req','-in','server.csr','-CA','ca.pem','-CAkey','ca.key','-CAcreateserial',
            '-days','2','-extfile','server.ext','-out','server.pem')
    ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version=ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(root/'server.pem',root/'server.key')
    return ctx,root/'ca.pem'

def wire(ctx,ca,tls,scenario):
    name=tls+'-'+scenario
    db=ROOT/(name+'.sqlite3')
    messages=[]; errors=[]
    with socket.socket() as listener:
        listener.bind(('127.0.0.1',0))
        listener.listen(1); listener.settimeout(8)
        port=listener.getsockname()[1]
        def serve():
            conn=None
            try:
                conn,_=listener.accept(); conn.settimeout(5)
                def send(data):
                    conn.sendall(data)
                def line():
                    data=bytearray()
                    while not data.endswith(b'\r\n'):
                        chunk=conn.recv(1)
                        if not chunk:
                            raise EOFError('unexpected EOF')
                        data.extend(chunk)
                        require(len(data)<=4096,'line size')
                    return bytes(data)
                def expect(value):
                    require(line()==value,'unexpected SMTP command')
                if tls=='implicit':
                    conn=ctx.wrap_socket(conn,server_side=True)
                send(b'220 fixture\r\n')
                expect(b'EHLO fixture.invalid\r\n')
                if tls=='starttls':
                    send(b'250-fixture\r\n250 STARTTLS\r\n')
                    expect(b'STARTTLS\r\n'); send(b'220 ready\r\n')
                    conn=ctx.wrap_socket(conn,server_side=True)
                    expect(b'EHLO fixture.invalid\r\n')
                send(b'250-fixture\r\n250 AUTH PLAIN\r\n')
                expect(b'AUTH PLAIN '+base64.b64encode(b'\0fixture-user\0fixture-password')+b'\r\n')
                send(b'235 authenticated\r\n')
                expect(b'MAIL FROM:<sender@fixture.invalid>\r\n'); send(b'250 ok\r\n')
                expect(b'RCPT TO:<receiver@fixture.invalid>\r\n'); send(b'250 ok\r\n')
                expect(b'DATA\r\n'); send(b'354 go\r\n')
                data=bytearray()
                while True:
                    row=line()
                    if row==b'.\r\n':
                        break
                    data.extend(row[1:] if row.startswith(b'..') else row)
                    require(len(data)<=32768,'message size')
                messages.append(bytes(data))
                if scenario=='uncertain':
                    return
                reply={'accepted':b'250 accepted\r\n','crash':b'250 accepted\r\n',
                       'rejected':b'550 rejected\r\n','retry':b'451 temporary\r\n'}[scenario]
                send(reply)
                if scenario in ('accepted','crash'):
                    expect(b'QUIT\r\n')
                    try:
                        send(b'221 bye\r\n')
                    except (OSError,ssl.SSLError):
                        pass
            except Exception as exc:
                errors.append(type(exc).__name__+': '+str(exc))
            finally:
                if conn is not None:
                    conn.close()
        thread=threading.Thread(target=serve,daemon=True); thread.start()
        try:
            print(execute(name,[str(BIN),str(db),tls,str(port),str(ca),str(TEMPLATES)]),flush=True)
        finally:
            thread.join(10)
        require(not thread.is_alive() and not errors, str(errors))
    rows=inspect(db)
    require(len(rows)==1 and len(messages)==1,'wire/journal count')
    mid,state,attempt,due,outcome,reason,code,finished,started=rows[0]
    msg=BytesParser(policy=policy.default).parsebytes(messages[0])
    require(not msg.defects and msg['Message-ID']=='<'+mid+'>','message identity')
    require(msg['Subject']=='Consumer snapshot','subject')
    body=msg.get_body(('html',)).get_content().strip()
    require('Brand A' in body if tls=='implicit' else 'Brand B' in body,'branding')
    if tls=='starttls':
        require('&lt;sample&gt;' in body and '&amp;' in body and '<sample>' not in body,'HTML escaping')
    with closing(sqlite3.connect(db.as_uri()+'?mode=ro',uri=True)) as conn:
        payload=conn.execute('SELECT Payload FROM MailOutbox').fetchone()[0]
    subject,snapshot=payload.split(b'\0',1)
    require(subject==b'Consumer snapshot','persisted subject')
    require(snapshot.decode().strip().replace('\r\n','\n')==body.replace('\r\n','\n'),'persisted rendered body')
    require((state,attempt,due,outcome,reason,code)==(3,1,0,1,0,250) and finished>=started,'durable accepted')
    print('===== '+name+' PASS =====',flush=True)

with tempfile.TemporaryDirectory(dir=ROOT) as tls_dir:
    ctx,ca=make_tls(Path(tls_dir))
    for tls in ('implicit','starttls'):
        wire(ctx,ca,tls,'accepted')
print('===== EMAIL INDEPENDENT CONSUMER PASS =====',flush=True)
