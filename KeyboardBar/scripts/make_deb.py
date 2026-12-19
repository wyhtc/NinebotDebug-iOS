#!/usr/bin/env python3
import io, os, sys, tarfile, time

def tar_bytes(entries):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode='w:gz', format=tarfile.GNU_FORMAT) as tf:
        for arcname, path in entries:
            info = tf.gettarinfo(path, arcname=arcname)
            info.uid = 0; info.gid = 0; info.uname = ''; info.gname = ''
            info.mtime = int(time.time())
            if info.isfile():
                info.mode = 0o644
                with open(path, 'rb') as f:
                    tf.addfile(info, f)
            else:
                tf.addfile(info)
    return buf.getvalue()

def ar_member(name, data):
    hdr = f"{name:<16}{int(time.time()):<12}{0:<6}{0:<6}{'100644':<8}{len(data):<10}`\n".encode()
    assert len(hdr) == 60
    return hdr + data + (b'\n' if len(data) % 2 else b'')

def main():
    dylib, plist, control, out = sys.argv[1:5]
    base = 'Library/MobileSubstrate/DynamicLibraries'
    # control tar
    ctar = tar_bytes([('./control', control)])
    # data tar: mimic original layout (control at root + dylib + plist)
    dtar = tar_bytes([
        ('./control', control),
        (f'./{base}/KeyboardBar.dylib', dylib),
        (f'./{base}/KeyboardBar.plist', plist),
    ])
    deb = b'!<arch>\n'
    deb += ar_member('debian-binary', b'2.0\n')
    deb += ar_member('control.tar.gz', ctar)
    deb += ar_member('data.tar.gz', dtar)
    with open(out, 'wb') as f:
        f.write(deb)
    print('wrote', out, len(deb), 'bytes')

if __name__ == '__main__':
    main()
